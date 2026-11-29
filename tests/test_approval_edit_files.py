"""File summaries for edit approvals across hook, policy and SDK tool shapes."""

import json

import pytest

from omnigent.approval_edit_files import approval_edit_files


@pytest.mark.parametrize(
    ("tool", "data", "expected"),
    [
        (
            "mcp__omnigent__sys_os_edit",
            {"path": "a", "old_string": "stay\na\nkeep\nb", "new_string": "stay\nx\nkeep\ny"},
            [{"path": "a", "kind": "modify", "lines_added": 2, "lines_removed": 2}],
        ),
        (
            "edit",
            {
                "filePath": "a",
                "edits": [
                    {"oldText": "a", "newText": "a\n"},
                    {"oldString": "x\ny", "newString": ""},
                ],
            },
            [{"path": "a", "kind": "modify", "lines_added": 1, "lines_removed": 2}],
        ),
        (
            "Write",
            {"file_path": "a", "content": "one\ntwo\n"},
            [{"path": "a", "kind": "write", "lines_added": 2}],
        ),
        (
            "NotebookEdit",
            {"notebook_path": "n", "edit_mode": "insert", "new_source": "a\nb"},
            [{"path": "n", "kind": "modify", "lines_added": 2, "lines_removed": 0}],
        ),
        (
            "NotebookEdit",
            {"notebook_path": "n", "edit_mode": "delete"},
            [{"path": "n", "kind": "modify", "lines_added": 0}],
        ),
        (
            "Edit",
            {"file_path": "a", "old_string": "a", "new_string": "b", "replace_all": True},
            [{"path": "a", "kind": "modify"}],
        ),
        ("Edit", {"file_path": "a", "old_string": "old"}, [{"path": "a", "kind": "modify"}]),
        ("Bash", {"file_path": "a", "content": "never"}, []),
        ("Write", {"file_path": "a" * 2049}, []),
    ],
)
def test_single_file_edit_summary(tool, data, expected):
    assert approval_edit_files(tool, data) == expected
    assert approval_edit_files(tool, json.dumps(data)) == expected


def test_patch_preserves_order_and_never_lists_only_a_prefix():
    changes = [
        {"path": "src/a", "kind": "add", "diff": "new\nfile"},
        {
            "path": "src/b",
            "kind": {"type": "update"},
            "diff": "--- b\n+++ b\n@@ -1 +1 @@\n-old\n+new\n",
        },
        {"path": "src/c", "kind": {"type": "delete"}, "diff": "old"},
        {"path": "src/d", "kind": {"type": "update", "move_path": "src/e"}, "diff": ""},
    ]
    assert approval_edit_files("apply_patch", {"changes": changes}) == [
        {"path": "src/a", "kind": "create", "lines_added": 2, "lines_removed": 0},
        {"path": "src/b", "kind": "modify", "lines_added": 1, "lines_removed": 1},
        {"path": "src/c", "kind": "delete", "lines_added": 0, "lines_removed": 1},
        {"path": "src/d", "kind": "modify", "lines_added": 0, "lines_removed": 0},
    ]
    assert approval_edit_files("apply_patch", {"changes": changes * 33}) == []
    assert approval_edit_files("apply_patch", {"changes": [changes[0], {}]}) == []


def test_large_comparisons_keep_the_path_without_guessing_counts():
    before = "old\ncommon\n" * 2000
    after = "new\ncommon\n" * 2000
    assert approval_edit_files(
        "Edit", {"path": "sample", "old_string": before, "new_string": after}
    ) == [{"path": "sample", "kind": "modify"}]
