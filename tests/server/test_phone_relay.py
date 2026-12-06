"""The phone authenticates the workspace inside the upgraded connection."""

import asyncio
import ssl
from pathlib import Path

import pytest

from omnigent.server.phone_relay import WorkspacePhoneRelay, _accepts
from tests.e2e.resilience.lab.tls import TlsInterceptor

_AUTHORITY = b"workspace.example:443"
_HEAD = (
    b"GET /.well-known/omnigent-phone-relay HTTP/1.1\r\nHost: workspace.example:443\r\n"
    b"Upgrade: omnigent-phone-relay/1\r\nConnection: Upgrade\r\n\r\n"
)


@pytest.mark.parametrize(
    ("old", "new"),
    [
        (b"GET ", b"CONNECT "),
        (_AUTHORITY, b"other.example:443"),
        (b"/.well-known/omnigent-phone-relay ", b"/v1/sessions "),
        (b"Connection: Upgrade", b"Connection: close"),
        (b"omnigent-phone-relay/1", b"websocket"),
        (b"Host:", b"Host: other.example\r\nHost:"),
        (b"\r\n\r\n", b"\r\nOrigin: https://other.example\r\n\r\n"),
        (b"\r\n\r\n", b"\r\nTransfer-Encoding: chunked\r\n\r\n"),
    ],
)
def test_upgrade_is_workspace_specific(old: bytes, new: bytes) -> None:
    assert _accepts(_HEAD, _AUTHORITY)
    assert not _accepts(_HEAD.replace(old, new), _AUTHORITY)


@pytest.mark.asyncio
async def test_one_workspace_tls_session_survives_upgrade(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.chdir(tmp_path)
    ca = TlsInterceptor(tmp_path / "certs")
    host = "workspace.example"
    origin_tls = ca.server_context(host)
    trust = ssl.create_default_context(cafile=str(ca.ca_path))
    upstream = Path("workspace.sock")
    relay = WorkspacePhoneRelay(_AUTHORITY.decode(), upstream)
    disconnected = asyncio.Event()

    async def workspace(reader: asyncio.StreamReader, writer: asyncio.StreamWriter) -> None:
        try:
            while request := await reader.readuntil(b"\r\n\r\n"):
                assert request.startswith(b"GET /v1/sessions HTTP/1.1\r\n")
                if b"\r\nAuthorization: Bearer phone-fixture\r\n" in request:
                    body, status = b'{"data":[{"id":"session-1"}]}', b"200 OK"
                else:
                    body, status = b"", b"401 Unauthorized"
                writer.write(
                    b"HTTP/1.1 "
                    + status
                    + b"\r\nContent-Length: "
                    + str(len(body)).encode()
                    + b"\r\n\r\n"
                    + body
                )
                await writer.drain()
        except (OSError, asyncio.IncompleteReadError):
            pass
        finally:
            writer.close()
            disconnected.set()

    async with (
        await asyncio.start_unix_server(workspace, path=upstream, ssl=origin_tls),
        await asyncio.start_server(relay.handle, "127.0.0.1", 0, ssl=origin_tls) as ingress,
        asyncio.timeout(10),
    ):
        port = ingress.sockets[0].getsockname()[1]
        reader, writer = await asyncio.open_connection(
            "127.0.0.1", port, ssl=trust, server_hostname=host
        )
        try:
            writer.write(_HEAD)
            await writer.drain()
            assert (await reader.readuntil(b"\r\n\r\n")).startswith(b"HTTP/1.1 101 ")
            await writer.start_tls(trust, server_hostname=host)
            writer.write(b"GET /v1/sessions HTTP/1.1\r\nHost: workspace.example\r\n\r\n")
            assert (await reader.readuntil(b"\r\n\r\n")).startswith(b"HTTP/1.1 401 ")
            writer.write(
                b"GET /v1/sessions HTTP/1.1\r\nHost: workspace.example\r\n"
                b"Authorization: Bearer phone-fixture\r\n\r\n"
            )
            assert (await reader.readuntil(b"\r\n\r\n")).startswith(b"HTTP/1.1 200 ")
            assert await reader.readuntil(b"]}") == b'{"data":[{"id":"session-1"}]}'
        finally:
            writer.close()
        await disconnected.wait()


@pytest.mark.asyncio
async def test_upgrade_fails_if_the_workspace_listener_is_down(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.chdir(tmp_path)
    relay = WorkspacePhoneRelay(_AUTHORITY.decode(), Path("missing.sock"))
    async with (
        await asyncio.start_unix_server(relay.handle, path="ingress.sock"),
        asyncio.timeout(5),
    ):
        for head, expected in [
            (_HEAD.replace(_AUTHORITY, b"other.example"), b"403"),
            (_HEAD, b"502"),
        ]:
            reader, writer = await asyncio.open_unix_connection("ingress.sock")
            writer.write(head)
            assert (await reader.read()).split()[1] == expected
            writer.close()
            await writer.wait_closed()
