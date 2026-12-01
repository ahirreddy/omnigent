"""Observe Claude Code's queue journal and advance its existing queue from the empty prompt."""

from __future__ import annotations

import hashlib
import json
import os
import re
import threading
from functools import lru_cache
from pathlib import Path

from rich.ansi import AnsiDecoder
from rich.style import Style

from omnigent.harnesses.claude_native import bridge
from omnigent.harnesses.claude_native.submission import submission_keys


class _Journal:
    def __init__(self, path: Path, native_id: str) -> None:
        self.path = path
        self.native_id = native_id
        self.lock = threading.Lock()
        self.last_action: str | None = None
        self.inode = 0
        self.offset = 0
        self.rows: list[tuple[str, str]] = []

    def read(self) -> list[tuple[str, str]]:
        with self.lock, self.path.open("rb") as stream:
            stat = os.fstat(stream.fileno())
            if stat.st_ino != self.inode or stat.st_size < self.offset:
                self.rows.clear()
                self.last_action = None
                self.inode, self.offset = stat.st_ino, 0
            stream.seek(self.offset)
            for line in stream:
                if not line.endswith(b"\n"):
                    break
                self.offset += len(line)
                if b'"queue-operation"' not in line:
                    continue
                try:
                    event = json.loads(line)
                except (UnicodeDecodeError, ValueError):
                    continue
                if not isinstance(event, dict) or event.get("sessionId") != self.native_id:
                    continue
                if event.get("type") != "queue-operation" or event.get("isSidechain"):
                    continue
                operation, text = event.get("operation"), event.get("content")
                if operation == "enqueue":
                    key = f"{self.native_id}/{self.inode}/{self.offset}"
                    self.rows.append((key, text if isinstance(text, str) else ""))
                elif operation == "dequeue" and self.rows:
                    self.rows.pop(0)
                elif operation == "remove":
                    match = next((row for row in self.rows if row[1] == text), None)
                    if match:
                        self.rows.remove(match)
            return list(self.rows)


@lru_cache(maxsize=64)
def _journal(path: Path, native_id: str) -> _Journal:
    return _Journal(path, native_id)


def _offers_send_now(capture: str, keys: tuple[str, ...]) -> bool:
    """Match Claude's shortcut and empty editor, including a dim, clipped placeholder."""
    decoder = AnsiDecoder()
    rendered = [decoder.decode_line(row) for row in capture.splitlines()]
    lines = [row.plain for row in rendered]
    pane = "\n".join(lines)
    if not bridge._composer_reads_clear(bridge._composer_box(pane)):
        return False
    if bridge._occupying_surface(pane) is not None:
        return False
    opening, closing = bridge._composer_frame_rule_indices(lines)[-2:]
    chord = [key.lower().replace("c-", "ctrl+") for key in keys]
    hint = r"\s+".join(re.escape(word) for word in [*chord, "to", "send", "now"])
    # A shortcut above a more recent prompt belongs to the transcript.
    after_prompt = next(
        (i + 1 for i in range(opening - 1, -1, -1) if lines[i].lstrip().startswith("❯")), 0
    )
    if not re.search(
        rf"^[ \t]*{hint}[ \t]*$",
        "\n".join(lines[after_prompt:opening]),
        re.IGNORECASE | re.MULTILINE,
    ):
        return False
    prompt = rendered[bridge._first_non_blank(lines, opening + 1, closing)]
    content = prompt.plain.strip()
    if content == "❯":
        return True
    if not content.startswith("❯"):
        return False
    message = content[1:].strip()
    full = bridge._QUEUED_MESSAGE_HINT
    if message != full and not (
        message.startswith("Press up") and message.endswith("…") and full.startswith(message[:-1])
    ):
        return False
    # The cursor can invert the first character. The rest of the placeholder stays dim.
    start = prompt.plain.index(message)
    return any(
        isinstance(span.style, Style)
        and span.style.dim
        and span.start <= start + 1
        and span.end >= start + len(message)
        for span in prompt.spans
    )


def native_queue(directory: Path, session_id: str, action: str | None) -> dict[str, object]:
    """Advance the observed queue only from an empty Claude prompt."""
    if bridge.read_active_session_id(directory) != session_id:
        raise ValueError("The native session changed.")
    path = bridge.read_transcript_path(directory)
    native = bridge.read_claude_session_id(directory)
    journal = _journal(path, native) if path and native else None
    rows = journal.read() if journal and path and native and path.is_file() else []
    token = None
    target = bridge.read_tmux_target(directory)
    keys = submission_keys(directory, "steer")
    if rows and target and keys and not bridge.has_pending_user_prompt(directory):
        pane = bridge._capture_pane(target["socket_path"], target["tmux_target"], styled=True)
        if _offers_send_now(pane, keys):
            token = hashlib.sha256("\n".join(key for key, _ in rows).encode()).hexdigest()
    if journal and token == journal.last_action:
        token = None
    if action is not None:
        if token != action or not target or not keys or not journal:
            raise ValueError("The queue or terminal prompt changed.")
        with journal.lock:
            if journal.last_action == action or journal.rows != rows:
                raise ValueError("The queue action already ran or its items changed.")
            journal.last_action = action
            bridge._run_tmux(
                target["socket_path"], "send-keys", "-t", target["tmux_target"], *keys
            )
    return {
        "scope": "all",
        "items": [
            {"id": key, "text": text or "Queued input", "action": token if index == 0 else None}
            for index, (key, text) in enumerate(rows)
        ],
    }
