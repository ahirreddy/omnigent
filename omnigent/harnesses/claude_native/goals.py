"""Follow the native goal records Claude Code itself restores from its transcript."""

from __future__ import annotations

import json
from dataclasses import dataclass
from pathlib import Path

from omnigent.harnesses.claude_native.bridge import _transcript_timestamp
from omnigent.native.goals import NativeGoal


@dataclass
class ClaudeGoalTranscript:
    """Read complete records incrementally, starting with the latest known state on reattach."""

    identity: tuple[Path, int, str] | None = None
    offset: int = 0
    observation: tuple[int, NativeGoal | None] | None = None

    def read(self, path: Path, native_id: str) -> tuple[int, NativeGoal | None] | None:
        try:
            stat = path.stat()
            identity = (path, stat.st_ino, native_id)
            if identity != self.identity or stat.st_size < self.offset:
                if self.identity is None or self.identity[2] != native_id:
                    self.observation = None
                self.identity, self.offset = identity, 0
            if stat.st_size == self.offset:
                return self.observation
            with path.open("rb") as stream:
                stream.seek(self.offset)
                for line in stream:
                    if not line.endswith(b"\n"):
                        break
                    self.offset += len(line)
                    if b'"goal_status"' not in line:
                        continue
                    try:
                        record = json.loads(line)
                    except (ValueError, UnicodeDecodeError):
                        continue
                    if (
                        not isinstance(record, dict)
                        or record.get("type") != "attachment"
                        or record.get("isSidechain") is True
                        or record.get("sessionId") != native_id
                    ):
                        continue
                    attachment = record.get("attachment")
                    if (
                        not isinstance(attachment, dict)
                        or attachment.get("type") != "goal_status"
                        or type(attachment.get("met")) is not bool
                        or type(attachment.get("failed", False)) is not bool
                    ):
                        continue
                    stamp = _transcript_timestamp(record.get("timestamp"))
                    if stamp is None or stamp <= 0:
                        continue
                    condition = attachment.get("condition")
                    if (
                        not isinstance(condition, str)
                        or not condition.strip()
                        or len(condition) > 4000
                    ):
                        continue
                    goal = None
                    if not attachment["met"] and not attachment.get("failed"):
                        goal = NativeGoal(objective=condition, status="active")
                    micros = round(stamp * 1_000_000)
                    if self.observation is None or micros >= self.observation[0]:
                        self.observation = (micros, goal)
        except OSError:
            return None
        return self.observation
