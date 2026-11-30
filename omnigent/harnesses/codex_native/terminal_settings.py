"""Mode observations from Codex's mounted composer and permissions picker."""

from __future__ import annotations

import re

from omnigent.codex_approval_modes import (
    CODEX_NATIVE_PERMISSION_PRESETS,
    codex_permission_switch_confirmed,
)

_FOOTER = re.compile(r"^.+ · .+ · ← for agents(?:\s+(Plan|Default) mode \(⇧tab to cycle\))?$")
_CURRENT = re.compile(r"^\s*(?:›\s*)?\d+\.\s+(.+?)\s+\(current\)(?:\s{2,}.*)?$")


def terminal_modes(
    screen: str, *, was_permissions_menu: bool = False
) -> tuple[str | None, str | None]:
    """Read only the footer below the composer or the current row in an open picker."""
    lines = [line.strip() for line in screen.splitlines() if line.strip()]
    if lines and lines[-1] == "enter select · esc back":
        title = next(
            (i for i in reversed(range(len(lines))) if lines[i] == "Update Model Permissions"),
            None,
        )
        if title is not None:
            selected = [
                m.group(1) for row in lines[title + 1 : -1] if (m := _CURRENT.fullmatch(row))
            ]
            if len(selected) == 1:
                preset = next(
                    (
                        preset.value
                        for preset in CODEX_NATIVE_PERMISSION_PRESETS
                        if preset.label == selected[0]
                    ),
                    None,
                )
                return None, preset
        return None, None
    if len(lines) >= 2 and lines[-2].startswith("›"):
        if footer := _FOOTER.fullmatch(lines[-1]):
            approval = None
            if (
                was_permissions_menu
                and len(lines) >= 3
                and lines[-3].startswith(
                    ("• Permission selection requested: ", "• Permissions updated to ")
                )
            ):
                # Codex places its local acknowledgement directly above the returning composer.
                approval = next(
                    (
                        p.value
                        for p in CODEX_NATIVE_PERMISSION_PRESETS
                        if codex_permission_switch_confirmed(lines[-3][2:], p.label)
                    ),
                    None,
                )
            return ("plan" if footer.group(1) == "Plan" else "default"), approval
    return None, None
