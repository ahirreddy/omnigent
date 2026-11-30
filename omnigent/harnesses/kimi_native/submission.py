"""Timing-specific actions and acknowledgments from a running Kimi Code terminal."""

from __future__ import annotations

import json
import re
import time
from contextlib import ExitStack
from pathlib import Path
from typing import BinaryIO

from omnigent.harnesses.kimi_native import bridge
from omnigent.harnesses.kimi_native.forwarder import _row_to_item, active_turn_wire
from omnigent.inner.executor import InjectionDeliveryAmbiguous


def _queue_rows(pane: bridge._KimiPaneState) -> list[str]:
    """Read only the rows attached to Kimi's queue footer."""
    for index, line in enumerate(pane.lines):
        if not re.fullmatch(r"(?:\d+ queued · )?↑ to edit · .+", line.strip()):
            continue
        rows = []
        for row in reversed(pane.lines[:index]):
            if not row.strip().startswith("❯ "):
                break
            rows.append(row.strip()[2:])
        return rows
    return []


def available_modes(
    directory: Path, info: dict[str, str], pane: bridge._KimiPaneState
) -> list[str]:
    version = re.fullmatch(r"(\d+)\.(\d+)\.(\d+)", info.get("version", ""))
    if (
        not version
        or not pane.ready
        or pane.exit_armed
        or pane.trust_visible
        or bridge._approval_pending(pane)
    ):
        return []
    if not (pane.input_line or "").lstrip(" │").startswith(">"):
        return []
    wire = active_turn_wire(directory)
    if wire is None or not wire.is_file():
        return []
    release = tuple(map(int, version.groups()))
    # Ctrl-Q always queues, even when the user's Enter preference is Steer.
    modes = ["queue"] if release >= (2, 7, 0) else []
    # Ctrl-S also steers already queued messages. Never promote another draft.
    if release >= (0, 41, 0) and not any("↑ to edit · " in line for line in pane.lines):
        modes.append("steer")
    return modes


def _queue_matches(pane: bridge._KimiPaneState, text: str) -> int:
    expected = " ".join(text.split())
    return sum(
        row == expected or (row.endswith("…") and len(row) >= 12 and expected.startswith(row[:-1]))
        for row in _queue_rows(pane)
    )


def _steer_seen(wire: BinaryIO, text: str) -> bool:
    """Consume complete records appended after this key, leaving a partial last row for retry."""
    while True:
        offset = wire.tell()
        line = wire.readline()
        if not line.endswith(b"\n"):
            wire.seek(offset)
            return False
        try:
            record = json.loads(line)
        except (UnicodeError, ValueError):
            continue
        if isinstance(record, dict) and record.get("type") == "turn.steer":
            item = _row_to_item(0, record)
            if item is not None and item.text.strip() == text.strip():
                return True


def submit_visible_draft(
    directory: Path, socket: str, target: str, pane: bridge._KimiPaneState, mode: str, text: str
) -> None:
    """Send one native key and await Kimi's own queue row or durable turn.steer receipt."""
    info = bridge.read_tmux_info(directory)
    if info is None or (info["socket_path"], info["tmux_target"]) != (socket, target):
        raise bridge.KimiTuiNotReadyError("The Kimi terminal changed")
    if mode not in available_modes(directory, info, pane):
        raise bridge.KimiTuiNotReadyError("The Kimi terminal cannot accept this submission now")
    before = _queue_matches(pane, text)
    with ExitStack() as stack:
        wire = None
        if mode == "steer":
            path = active_turn_wire(directory)
            if path is None:
                raise bridge.KimiTuiNotReadyError("The Kimi turn finished")
            wire = stack.enter_context(path.open("rb"))
            wire.seek(0, 2)
        try:
            bridge._run_tmux(
                socket, "send-keys", "-t", target, "C-q" if mode == "queue" else "C-s"
            )
            deadline = time.monotonic() + bridge._SUBMIT_VERIFY_TIMEOUT_S
            while time.monotonic() < deadline:
                if wire is not None:
                    if _steer_seen(wire, text):
                        return
                else:
                    current = bridge._parse_pane(bridge._capture_pane(socket, target))
                    if current.editor_content == "" and _queue_matches(current, text) > before:
                        return
                time.sleep(bridge._POLL_INTERVAL_S)
        except (OSError, RuntimeError) as error:
            raise InjectionDeliveryAmbiguous(str(error)) from error
    raise InjectionDeliveryAmbiguous("Kimi did not confirm the selected action.")
