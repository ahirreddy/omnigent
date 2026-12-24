//! File change extraction, line diff counting, and preview re-indentation tests.

use omnigent_protocol::{ElicitationRequest, FromWire};
use serde_json::{Value, json};

use super::changes::format_preview;
use super::*;
use crate::client::test_support::fixture_json;
use FileChangeKind::{Create, Delete, Modify, Write};

const SESSION_RS: &str = "/Users/dev/omnigent/client-core/crates/omnigent-core/src/auth/session.rs";

fn card(label: &str) -> Decision {
    let shapes = fixture_json("decisions/FileChanges--ServerApprovalShapes.json");
    let value = shapes
        .get(label)
        .unwrap_or_else(|| panic!("no fixture {label}"));
    Decision::from_request(
        &ElicitationRequest::from_value(value.clone()).unwrap(),
        "conv_a",
    )
}

fn change(
    path: &str,
    kind: Option<FileChangeKind>,
    added: Option<u32>,
    removed: Option<u32>,
) -> FileChange {
    FileChange {
        path: path.to_owned(),
        kind,
        lines_added: added,
        lines_removed: removed,
    }
}

fn request_changes(params: &Value) -> Vec<FileChange> {
    let request =
        ElicitationRequest::from_value(json!({"elicitation_id": "x", "params": params})).unwrap();
    Decision::from_request(&request, "conv_a")
        .permissions
        .file_changes
}

fn tool_changes(preview: &str) -> Vec<FileChange> {
    request_changes(&json!({"content_preview": preview}))
}

#[test]
fn server_approval_shapes_extract_edit_patch_and_truncated_file_changes() {
    for (label, expected) in [
        (
            "claude-edit",
            vec![change(SESSION_RS, Some(Modify), Some(3), Some(1))],
        ),
        (
            "claude-multiedit",
            vec![change(
                "/Users/dev/omnigent/README.md",
                Some(Modify),
                Some(2),
                Some(1),
            )],
        ),
        (
            "claude-write",
            vec![change(
                "/Users/dev/omnigent/docs/notes.md",
                Some(Write),
                Some(4),
                None,
            )],
        ),
        (
            "claude-notebook",
            vec![change(
                "/Users/dev/analysis.ipynb",
                Some(Modify),
                Some(2),
                Some(0),
            )],
        ),
        (
            "devin-edit",
            vec![change("/repo/app.py", Some(Modify), Some(1), Some(1))],
        ),
        (
            "claude-edit-cut",
            vec![change(SESSION_RS, Some(Modify), None, None)],
        ),
        (
            "codex-apply-patch-cut",
            vec![
                change("/repo/src/a.rs", Some(Modify), Some(1), Some(1)),
                change("/repo/src/big.rs", Some(Create), None, None),
                change("/repo/src/z.rs", None, None, None),
            ],
        ),
        (
            "policy-apply-patch",
            vec![
                change("/repo/src/new.rs", Some(Create), Some(1), Some(0)),
                change("/repo/src/old.rs", Some(Delete), Some(0), Some(2)),
                change("/repo/src/main.rs", Some(Modify), Some(1), Some(1)),
            ],
        ),
        ("claude-bash", Vec::new()),
    ] {
        assert_eq!(card(label).permissions.file_changes, expected, "{label}");
    }
}

#[test]
fn message_tool_input_split_and_preview_reindent_bounds() {
    let edit = card("claude-edit");
    assert_eq!(
        edit.message.as_deref(),
        Some("Claude wants to call **Edit**")
    );
    let input = edit.tool_input.unwrap();
    assert!(input.starts_with(&format!("Edit({{\n  \"file_path\": \"{SESSION_RS}\"")));
    assert!(
        card("claude-edit-cut")
            .tool_input
            .unwrap()
            .ends_with("let value_2)")
    );

    let command = Decision::from_request(
        &ElicitationRequest::from_value(json!({
            "elicitation_id": "c",
            "params": {"message": "Run?", "command": "cargo test", "content_preview": "{\"command\": \"cargo test\"}"}
        }))
        .unwrap(),
        "conv_a",
    );
    assert_eq!(command.tool_input, None);

    assert_eq!(
        format_preview(r#"{"a": [], "b": {   "c": "x { y"}}"#).as_deref(),
        Some("{\n  \"a\": [],\n  \"b\": {\n    \"c\": \"x { y\"\n  }\n}")
    );
    assert_eq!(format_preview("   "), None);
    let deep = format_preview(&"[".repeat(50_000)).unwrap();
    assert!(deep.len() < 50_000 * 200);
}

#[test]
fn line_diff_counts_hunkless_diffs_and_explicit_file_change_summaries() {
    let edit = |old: &str, new: &str| {
        let preview = format!(
            "Edit({})",
            json!({"file_path": "/f", "old_string": old, "new_string": new})
        );
        let file = tool_changes(&preview).into_iter().next().unwrap();
        (file.lines_added.unwrap(), file.lines_removed.unwrap())
    };
    assert_eq!(edit("a\nb", "a\nb\n"), (1, 0));
    assert_eq!(edit("a\nb\n", "a\nb"), (0, 1));
    assert_eq!(edit("same", "same"), (0, 0));
    assert_eq!(edit("a\nx\nb\nc\n", "a\ny\nb\nz\nc\n"), (2, 1));
    let lines = |mark: &str| {
        (0..600)
            .map(|i| format!("{mark}{i}"))
            .collect::<Vec<_>>()
            .join("\n")
    };
    assert_eq!(edit(&lines("o"), &lines("n")), (600, 600));

    let diff_counts = |diff: &str| {
        let body = json!({"name": "apply_patch", "arguments": {"changes": [
            {"path": "/f", "kind": "update", "diff": diff},
        ]}});
        tool_changes(&body.to_string())
            .first()
            .map(|file| (file.lines_added, file.lines_removed))
    };
    assert_eq!(
        diff_counts("--- a\n+++ b\n+added\n"),
        Some((Some(1), Some(0)))
    );
    assert_eq!(diff_counts(""), None);

    let legacy = json!({"tool_name": "Edit", "tool_input": {
        "file_path": "src/file", "old_string": "old", "new_string": "new"
    }});
    assert_eq!(
        request_changes(&json!({"file_changes": [{"path": "  "}], "file_edit": legacy})),
        vec![change("src/file", Some(Modify), Some(1), Some(1))]
    );
    assert_eq!(
        request_changes(&json!({
            "content_preview": "Edit({",
            "file_changes": [{"path": "other", "kind": "write", "lines_added": 3}]
        })),
        vec![change("other", Some(Write), Some(3), None)]
    );
}

#[test]
fn multi_edit_notebook_and_malformed_previews() {
    let body = json!({"file_path": "/a", "edits": [
        {"old_string": "x", "new_string": "y"},
        {"old_string": "same", "new_string": "same"},
    ]});
    assert_eq!(
        tool_changes(&format!("MultiEdit({body})")),
        vec![change("/a", Some(Modify), Some(1), Some(1))]
    );
    assert_eq!(
        tool_changes(r#"MultiEdit({"file_path": "/a", "edits": [{"old_string": "x", "new_str"#),
        vec![change("/a", Some(Modify), None, None)]
    );

    for (mode, expected) in [
        ("replace", (Some(2), None)),
        ("insert", (Some(2), Some(0))),
        ("delete", (Some(0), None)),
        ("other", (None, None)),
    ] {
        let input = json!({"notebook_path": "/n.ipynb", "new_source": "a\nb\n", "edit_mode": mode});
        let files = tool_changes(&format!("NotebookEdit({input})"));
        assert_eq!((files[0].lines_added, files[0].lines_removed), expected);
    }

    for invalid in [
        "Edit(not json)",
        "Edit({\"old_string\": \"a\", \"new_string\": \"b\"})",
        "free text (or not)",
    ] {
        assert_eq!(tool_changes(invalid), Vec::new(), "{invalid}");
    }
    let arguments = json!({"path": "/a", "content": "x\n"}).to_string();
    assert_eq!(
        tool_changes(&json!({"name": "write", "arguments": arguments}).to_string()),
        vec![change("/a", Some(Write), Some(1), None)]
    );
}

#[test]
fn apply_patch_and_legacy_codex_file_change_shapes() {
    let patch = |changes: Value| {
        tool_changes(&json!({"name": "apply_patch", "arguments": {"changes": changes}}).to_string())
    };
    assert_eq!(
        patch(json!([
            {"path": "/odd", "kind": {"type": "brand_new"}, "diff": "x"},
            {"path": "/s", "kind": "add", "diff": "one\n"},
            {"path": "/same", "kind": {"type": "update"}, "diff": "@@ -1 +1 @@\n unchanged\n"},
            {"path": "/moved", "kind": {"type": "update", "move_path": "/new"}, "diff": "@@ -1 +1 @@\n x\n"},
        ])),
        vec![
            change("/s", Some(Create), Some(1), Some(0)),
            change("/moved", Some(Modify), Some(0), Some(0)),
        ]
    );

    let entries = json!({"fileChanges": {
        "/add": {"add": {"content": "one\ntwo\n"}},
        "/del": {"delete": {"content": "one\n"}},
        "/upd": {"update": {"unified_diff": "--- a\n+++ b\n+new\n-old\n"}},
        "/none": {},
    }})
    .to_string();
    let files = request_changes(&json!({
        "phase": "codex_apply_patch_approval", "content_preview": entries
    }));
    assert_eq!(
        files,
        vec![
            change("/add", Some(Create), Some(2), Some(0)),
            change("/del", Some(Delete), Some(0), Some(1)),
            change("/none", None, None, None),
            change("/upd", Some(Modify), Some(1), Some(1)),
        ]
    );
    assert_eq!(
        request_changes(&json!({
            "phase": "codex_apply_patch_approval",
            "content_preview": "{}",
            "files": ["/listed", "", 7],
        })),
        vec![change("/listed", None, None, None)]
    );
}
