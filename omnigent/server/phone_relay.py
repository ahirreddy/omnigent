"""Workspace ingress for paired Omnigent phones, behind the workspace's HTTPS listener."""

from __future__ import annotations

import argparse
import asyncio
import os
from collections.abc import Sequence
from pathlib import Path

_PATH = b"/.well-known/omnigent-phone-relay"
_UPGRADE = b"omnigent-phone-relay/1"
_MAX_HEAD = 8192
_SWITCHING = (
    b"HTTP/1.1 101 Switching Protocols\r\nConnection: Upgrade\r\nUpgrade: "
    + _UPGRADE
    + b"\r\n\r\n"
)


def _accepts(head: bytes, authority: bytes) -> bool:
    """Accept only the workspace upgrade. Request headers never select the destination."""
    lines = head.removesuffix(b"\r\n\r\n").split(b"\r\n")
    if lines[0] != b"GET " + _PATH + b" HTTP/1.1":
        return False
    headers: dict[bytes, bytes] = {}
    for line in lines[1:]:
        name, colon, value = line.partition(b":")
        name = name.lower()
        if not colon or not name or name.strip() != name or name in headers:
            return False
        headers[name] = value.strip().lower()
    return (
        headers.get(b"host") == authority
        and headers.get(b"upgrade") == _UPGRADE
        and b"upgrade" in {token.strip() for token in headers.get(b"connection", b"").split(b",")}
        and b"transfer-encoding" not in headers
        and headers.get(b"content-length", b"0") == b"0"
        and b"origin" not in headers
    )


async def _copy(reader: asyncio.StreamReader, writer: asyncio.StreamWriter) -> None:
    while data := await reader.read(32 * 1024):
        writer.write(data)
        await writer.drain()


class WorkspacePhoneRelay:
    """A reverse proxy between two operator-owned Unix sockets on the workspace ingress."""

    def __init__(self, authority: str, workspace_tls_socket: Path) -> None:
        self._authority = authority.lower().encode("ascii")
        self._workspace_tls_socket = workspace_tls_socket
        self._active = 0

    async def handle(self, reader: asyncio.StreamReader, writer: asyncio.StreamWriter) -> None:
        """Send the phone's inner TLS stream to the selected workspace HTTPS listener."""
        upstream = None
        self._active += 1
        try:
            if self._active > 256:
                writer.write(b"HTTP/1.1 503 Service Unavailable\r\nConnection: close\r\n\r\n")
                await writer.drain()
                return
            async with asyncio.timeout(10):
                head = await reader.readuntil(b"\r\n\r\n")
                if len(head) > _MAX_HEAD or not _accepts(head, self._authority):
                    writer.write(b"HTTP/1.1 403 Forbidden\r\nConnection: close\r\n\r\n")
                    await writer.drain()
                    return
                try:
                    origin, upstream = await asyncio.open_unix_connection(
                        self._workspace_tls_socket
                    )
                except OSError:
                    writer.write(b"HTTP/1.1 502 Bad Gateway\r\nConnection: close\r\n\r\n")
                    await writer.drain()
                    return
                writer.write(_SWITCHING)
                await writer.drain()
            async with asyncio.TaskGroup() as group:
                pumps = {
                    group.create_task(_copy(reader, upstream)),
                    group.create_task(_copy(origin, writer)),
                }
                _, pending = await asyncio.wait(pumps, return_when=asyncio.FIRST_COMPLETED)
                for pump in pending:
                    pump.cancel()
        except* (OSError, TimeoutError, asyncio.IncompleteReadError, asyncio.LimitOverrunError):
            # A disconnected peer or an incomplete handshake ends this tunnel.
            pass
        finally:
            self._active -= 1
            if upstream is not None:
                upstream.close()
            writer.close()


async def _serve(args: argparse.Namespace) -> None:
    relay = WorkspacePhoneRelay(args.authority, args.workspace_tls_socket)
    os.umask(0o077)
    async with await asyncio.start_unix_server(
        relay.handle, path=args.listen_socket, limit=_MAX_HEAD
    ) as server:
        await server.serve_forever()


def main(argv: Sequence[str] | None = None) -> None:
    """Run the workspace-side endpoint for the built-in Mac relay."""
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--authority", required=True, help="workspace HTTPS host:port")
    parser.add_argument("--listen-socket", type=Path, required=True)
    parser.add_argument("--workspace-tls-socket", type=Path, required=True)
    args = parser.parse_args(argv)
    if args.listen_socket.resolve() == args.workspace_tls_socket.resolve():
        parser.error("the two sockets must be distinct")
    asyncio.run(_serve(args))


if __name__ == "__main__":
    main()
