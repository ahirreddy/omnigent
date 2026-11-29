"""Explicit Claude Code composer actions supported by the running terminal."""

from __future__ import annotations

import json
import re
from pathlib import Path

from omnigent.harnesses.claude_native.delivery_diagnostics import claude_code_version
from omnigent.harnesses.claude_native.status_file import sessions_dir

_ACTIONS = {
    "queue": ((2, 1, 247), "chat:queueSubmit", "ctrl+x enter"),
    "steer": ((2, 1, 275), "chat:sendNow", "ctrl+x ctrl+s"),
}


def submission_keys(bridge_dir: Path, mode: str) -> tuple[str, ...] | None:
    """Read the running CLI version and resolve its portable terminal binding."""
    version = claude_code_version(bridge_dir).get("claude_code_version")
    match = re.match(r"^(\d+)\.(\d+)\.(\d+)(?:$|[-+ ])", str(version))
    if mode not in _ACTIONS or match is None:
        return None
    minimum, action, default_keys = _ACTIONS[mode]
    if tuple(map(int, match.groups())) < minimum:
        return None
    bindings: dict[str, object] = {default_keys: action}
    try:
        overrides = json.loads((sessions_dir().parent / "keybindings.json").read_text())
        for group in overrides["bindings"]:
            if group["context"] in ("Chat", "Global"):
                bindings.update({key.lower(): value for key, value in group["bindings"].items()})
    except FileNotFoundError:
        pass
    except (OSError, ValueError, KeyError, TypeError, AttributeError):
        return None
    for chord, bound in bindings.items():
        keys = chord.split()
        if (
            bound == action
            and keys
            and all(key == "enter" or re.fullmatch(r"ctrl\+[a-z]", key) for key in keys)
        ):
            return tuple("Enter" if key == "enter" else f"C-{key[-1]}" for key in keys)
    return None
