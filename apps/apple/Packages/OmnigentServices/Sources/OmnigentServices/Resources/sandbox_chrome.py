"""Serve one private, sandboxed browser through the lifetime of a sandbox SSH channel."""

import asyncio
import contextlib
import json
import shutil
import socket
import struct
import sys
import tempfile

# Use the installed runner's viewer protocol. Do not proxy raw DevTools or design requests.
CONTROLS = frozenset(
    {
        "resize",
        "frame_ack",
        "mouse",
        "key",
        "text",
        "navigate",
        "back",
        "forward",
        "reload",
        "new_tab",
        "select_tab",
        "close_tab",
    }
)
MAX_INPUT = 1024 * 1024
MAX_OUTPUT = 8 * 1024 * 1024


class Viewer:
    def __init__(self, reader: asyncio.StreamReader) -> None:
        self.reader = reader
        self.lock = asyncio.Lock()

    async def receive(self) -> dict[str, str]:
        while True:
            try:
                size = int.from_bytes(await self.reader.readexactly(4), "big")
                if not 0 < size <= MAX_INPUT:
                    break
                text = (await self.reader.readexactly(size)).decode()
                control = json.loads(text)
            except (asyncio.IncompleteReadError, ValueError):
                break
            kind = control.get("type") if isinstance(control, dict) else None
            if isinstance(kind, str) and kind in CONTROLS:
                return {"type": "websocket.receive", "text": text}
        return {"type": "websocket.disconnect"}

    @staticmethod
    def _write(kind: bytes, data: bytes) -> None:
        if len(data) > MAX_OUTPUT:
            raise ValueError("Viewer frame too large")
        sys.stdout.buffer.write(struct.pack(">cI", kind, len(data)))
        sys.stdout.buffer.write(data)
        sys.stdout.buffer.flush()

    async def _send(self, kind: bytes, data: bytes) -> None:
        async with self.lock:
            await asyncio.to_thread(self._write, kind, data)

    async def send_text(self, data: str) -> None:
        await self._send(b"T", data.encode())

    async def send_bytes(self, data: bytes) -> None:
        await self._send(b"B", data)

    async def close(self, code: int = 1000, reason: str | None = None) -> None:
        del reason  # Only fixed status codes go back over SSH.
        await self._send(b"C", struct.pack(">H", code))


class DebugPipe:
    """Chrome reads NUL-delimited JSON on descriptor 3 and writes on descriptor 4."""

    def __init__(self, reader: asyncio.StreamReader, writer: asyncio.StreamWriter) -> None:
        self.reader = reader
        self.writer = writer

    async def send(self, message: str) -> None:
        self.writer.write(message.encode() + b"\0")
        await self.writer.drain()

    async def recv(self) -> bytes:
        return (await self.reader.readuntil(b"\0"))[:-1]

    async def close(self) -> None:
        self.writer.close()
        await self.writer.wait_closed()


async def serve(viewer: Viewer, browser: str, profile: str) -> None:
    try:
        from omnigent.runner.chrome_browser import CdpConnection, ChromeBrowserSession
    except ImportError:
        await viewer.close(4460)
        return

    parent, child = socket.socketpair()
    with parent, child:
        # Keep the subprocess descriptor mapping out of the multithreaded parent.
        process = await asyncio.create_subprocess_exec(
            sys.executable,
            "-I",
            "-c",
            "import os,sys; fd=int(sys.argv[1]); os.dup2(fd,3); os.dup2(fd,4); "
            "os.set_inheritable(fd,False) if fd>4 else None; os.execv(sys.argv[2],sys.argv[2:])",
            str(child.fileno()),
            browser,
            "--headless=new",
            "--remote-debugging-pipe",
            "--no-first-run",
            "--no-default-browser-check",
            "--disable-background-networking",
            "--disable-dev-shm-usage",
            f"--user-data-dir={profile}",
            "about:blank",
            pass_fds=(child.fileno(),),
            stdin=asyncio.subprocess.DEVNULL,
            stdout=asyncio.subprocess.DEVNULL,
            stderr=asyncio.subprocess.DEVNULL,
        )
        child.close()
        try:
            reader, writer = await asyncio.open_connection(sock=parent, limit=2 * MAX_OUTPUT)
            cdp = CdpConnection(DebugPipe(reader, writer))
            try:
                await ChromeBrowserSession(viewer, cdp, read_only=False).run()
            finally:
                await cdp.close()
        finally:
            if process.returncode is None:
                with contextlib.suppress(ProcessLookupError):
                    process.terminate()
                try:
                    await asyncio.wait_for(process.wait(), 3)
                except TimeoutError:
                    with contextlib.suppress(ProcessLookupError):
                        process.kill()
                    await process.wait()


async def main() -> None:
    reader = asyncio.StreamReader(limit=MAX_INPUT)
    pipe, _protocol = await asyncio.get_running_loop().connect_read_pipe(
        lambda: asyncio.StreamReaderProtocol(reader), sys.stdin.buffer
    )
    viewer = Viewer(reader)
    try:
        browser = shutil.which("google-chrome") or shutil.which("chromium")
        if not browser:
            await viewer.close(4460)
            return
        with tempfile.TemporaryDirectory(prefix="omnigent-chrome-") as profile:
            await serve(viewer, browser, profile)
    finally:
        pipe.close()


if __name__ == "__main__":
    asyncio.run(main())
