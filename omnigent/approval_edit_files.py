"""Bounded file and line summaries for approval cards whose tool preview may be truncated."""

from __future__ import annotations

import json
from typing import Any

_MAX_FILES = 128
_MAX_PATH = 2048
_MAX_TEXT = 1_048_576
_MAX_EDITS = 512
_MAX_DIFF_CELLS = 250_000


def _text(value: dict[str, Any], *keys: str) -> str | None:
    return next((value[k] for k in keys if isinstance(value.get(k), str)), None)


def _count_lines(text: str) -> int:
    return text.count("\n") + int(bool(text) and not text.endswith("\n"))


def _lines(text: str) -> list[str]:
    return text.removesuffix("\n").split("\n") if text else []


def _pair_counts(old: str, new: str, cells: int) -> tuple[int, int, int] | None:
    """Count the line diff after trimming equal ends, within the call's remaining LCS budget."""
    if old == new:
        return 0, 0, cells
    before, after = _lines(old), _lines(new)
    if before == after:
        return int(new.endswith("\n")), int(old.endswith("\n")), cells
    start = 0
    while start < min(len(before), len(after)) and before[start] == after[start]:
        start += 1
    old_end, new_end = len(before), len(after)
    while old_end > start and new_end > start and before[old_end - 1] == after[new_end - 1]:
        old_end -= 1
        new_end -= 1
    old_len, new_len = old_end - start, new_end - start
    if not old_len or not new_len:
        return new_len, old_len, cells
    old_middle, new_middle = before[start:old_end], after[start:new_end]
    if set(old_middle).isdisjoint(new_middle):
        return new_len, old_len, cells
    work = old_len * new_len
    if work > cells:
        return None
    previous = [0] * (new_len + 1)
    for old_line in old_middle:
        row = [0]
        for j, new_line in enumerate(new_middle):
            row.append(previous[j] + 1 if old_line == new_line else max(row[-1], previous[j + 1]))
        previous = row
    kept = previous[-1]
    return new_len - kept, old_len - kept, cells - work


def _edit_counts(data: dict[str, Any]) -> tuple[int, int] | None:
    edits = data.get("edits", [data])
    if not isinstance(edits, list) or len(edits) > _MAX_EDITS:
        return None
    added = removed = total_text = 0
    cells = _MAX_DIFF_CELLS
    for edit in edits:
        if not isinstance(edit, dict):
            return None
        old = _text(edit, "old_string", "oldText", "oldString")
        new = _text(edit, "new_string", "newText", "newString")
        if old is None or new is None:
            return None
        total_text += len(old) + len(new)
        if total_text > _MAX_TEXT or (
            (edit.get("replace_all") is True or edit.get("replaceAll") is True) and old != new
        ):
            return None
        counts = _pair_counts(old, new, cells)
        if counts is None:
            return None
        added += counts[0]
        removed += counts[1]
        cells = counts[2]
    return added, removed


def _file(path: str, kind: str, added: int | None, removed: int | None) -> dict[str, Any]:
    result: dict[str, Any] = {"path": path, "kind": kind}
    if added is not None:
        result["lines_added"] = added
    if removed is not None:
        result["lines_removed"] = removed
    return result


def _valid_path(path: str | None) -> bool:
    return bool(path and len(path) <= _MAX_PATH and path.strip() and "\0" not in path)


def _patch_files(changes: object) -> list[dict[str, Any]]:
    if not isinstance(changes, list) or len(changes) > _MAX_FILES:
        return []
    files = []
    budget = _MAX_TEXT
    for change in changes:
        if not isinstance(change, dict):
            return []
        path = _text(change, "path")
        if path is None or not _valid_path(path):
            return []
        kind = change.get("kind")
        move = _text(kind, "move_path", "movePath") if isinstance(kind, dict) else None
        operation = kind.get("type") if isinstance(kind, dict) else kind
        diff = _text(change, "diff")
        if diff is not None:
            budget -= len(diff)
        if operation == "add":
            files.append(
                _file(path, "create", _count_lines(diff) if diff is not None else None, 0)
            )
        elif operation == "delete":
            files.append(
                _file(path, "delete", 0, _count_lines(diff) if diff is not None else None)
            )
        elif operation == "update":
            added = removed = None
            if diff is not None and budget >= 0:
                lines = _lines(diff)
                headers = (
                    len(lines) >= 2 and lines[0].startswith("--- ") and lines[1].startswith("+++ ")
                )
                start = next(
                    (i for i, line in enumerate(lines) if line.startswith("@@")),
                    2 if headers else 0,
                )
                added = sum(line.startswith("+") for line in lines[start:])
                removed = sum(line.startswith("-") for line in lines[start:])
            if added != 0 or removed != 0 or (move and move != path):
                files.append(_file(path, "modify", added, removed))
        else:
            return []
    return files


def approval_edit_files(tool_name: object, tool_input: object) -> list[dict[str, Any]]:
    """Summarize recognized edit operations from their original input, without sending its text."""
    if not isinstance(tool_name, str):
        return []
    name = tool_name.removeprefix("mcp__omnigent__")
    if name not in {
        "Edit",
        "MultiEdit",
        "edit",
        "sys_os_edit",
        "Write",
        "write",
        "sys_os_write",
        "NotebookEdit",
        "apply_patch",
    }:
        return []
    if isinstance(tool_input, str) and len(tool_input) <= _MAX_TEXT:
        try:
            tool_input = json.loads(tool_input)
        except (ValueError, RecursionError):
            return []
    if not isinstance(tool_input, dict):
        return []
    if name == "apply_patch":
        return _patch_files(tool_input.get("changes"))
    path = (
        _text(tool_input, "notebook_path")
        if name == "NotebookEdit"
        else _text(tool_input, "file_path", "path", "filePath")
    )
    if path is None or not _valid_path(path):
        return []
    if name == "NotebookEdit":
        mode = tool_input.get("edit_mode", "replace")
        source = _text(tool_input, "new_source")
        added = (
            _count_lines(source) if source is not None and mode in ("insert", "replace") else None
        )
        return [
            _file(
                path, "modify", 0 if mode == "delete" else added, 0 if mode == "insert" else None
            )
        ]
    if name in {"Write", "write", "sys_os_write"}:
        content = _text(tool_input, "content")
        return [_file(path, "write", _count_lines(content) if content is not None else None, None)]
    counts = _edit_counts(tool_input)
    return [_file(path, "modify", *(counts or (None, None)))]
