"""The Mac's SSH adapter carries viewer frames, never arbitrary browser commands."""

import asyncio
import importlib.util
import io
import struct
import sys
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from unittest.mock import Mock, patch

spec = importlib.util.spec_from_file_location(
    "sandbox_chrome",
    Path(__file__).parents[1]
    / "Packages/OmnigentServices/Sources/OmnigentServices/Resources/sandbox_chrome.py",
)
adapter = importlib.util.module_from_spec(spec)
spec.loader.exec_module(adapter)


class SandboxChromeTests(unittest.IsolatedAsyncioTestCase):
    async def test_accepts_only_viewer_controls(self):
        reader = asyncio.StreamReader()
        viewer = adapter.Viewer(reader)
        message = '{"type":"text","text":"café"}'
        for text in ('{"type":"design"}', '{"type":[]}', '{"method":"Browser.close"}', message):
            data = text.encode()
            reader.feed_data(struct.pack(">I", len(data)) + data)
        reader.feed_eof()
        self.assertEqual(await viewer.receive(), {"type": "websocket.receive", "text": message})
        self.assertEqual(await viewer.receive(), {"type": "websocket.disconnect"})

    async def test_rejects_invalid_controls(self):
        for data in (struct.pack(">I", adapter.MAX_INPUT + 1), b"\0\0\0\3{}", b"\0\0\0\1\xff"):
            reader = asyncio.StreamReader()
            reader.feed_data(data)
            reader.feed_eof()
            self.assertEqual(
                await adapter.Viewer(reader).receive(), {"type": "websocket.disconnect"}
            )

    async def test_binary_frames_and_missing_runner_status(self):
        viewer = adapter.Viewer(asyncio.StreamReader())
        output = io.TextIOWrapper(io.BytesIO())
        with (
            redirect_stdout(output),
            patch.dict(sys.modules, {"omnigent.runner.chrome_browser": None}),
        ):
            await viewer.send_text("{}")
            await viewer.send_bytes(b"\0\xff")
            await adapter.serve(viewer, "unused", "unused")
        self.assertEqual(
            output.buffer.getvalue(),
            b"T\0\0\0\2{}B\0\0\0\2\0\xffC\0\0\0\2" + struct.pack(">H", 4460),
        )

    async def test_debug_pipe_preserves_message_boundaries(self):
        reader = asyncio.StreamReader()
        reader.feed_data(b'{"id":1}\0{"id":2}\0')
        writer = Mock(spec=asyncio.StreamWriter)
        pipe = adapter.DebugPipe(reader, writer)
        await pipe.send('{"id":3}')
        writer.write.assert_called_once_with(b'{"id":3}\0')
        writer.drain.assert_awaited_once()
        self.assertEqual(await pipe.recv(), b'{"id":1}')
        self.assertEqual(await pipe.recv(), b'{"id":2}')
        await pipe.close()
        writer.close.assert_called_once()
        writer.wait_closed.assert_awaited_once()
