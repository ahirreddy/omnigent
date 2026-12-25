//! File change extraction, line diff counting, and preview re-indentation tests.

use serde_json::{Value, json};

use super::changes::format_preview;
use super::tests::{card, params};
use super::*;
use crate::client::test_support::{fixture_json, json_str};
use FileChangeKind::{Create, Delete, Modify, Write};

const SESSION_RS: &str = "/Users/dev/omnigent/client-core/crates/omnigent-core/src/auth/session.rs";

fn fmt_changes(files: &[FileChange]) -> String {
    let opt = |n: Option<u32>| n.map_or_else(|| "-".into(), |c| c.to_string());
    files
        .iter()
        .map(|f| {
            let k = match f.kind {
                Some(Create) => "C",
                Some(Modify) => "M",
                Some(Delete) => "D",
                Some(Write) => "W",
                None => "_",
            };
            format!(
                "{}|{k}|{}/{}",
                f.path,
                opt(f.lines_added),
                opt(f.lines_removed)
            )
        })
        .collect::<Vec<_>>()
        .join("; ")
}
fn req_changes(value: &Value) -> String {
    fmt_changes(&params(value).permissions.file_changes)
}
fn tool_changes(preview: &str) -> String {
    req_changes(&json!({"content_preview": preview}))
}

#[test]
fn server_approval_shapes_and_preview_formatting() {
    let shapes = fixture_json("decisions/FileChanges--ServerApprovalShapes.json");
    for (label, want) in [
        ("claude-edit", "SESSION|M|3/1"),
        ("claude-multiedit", "/Users/dev/omnigent/README.md|M|2/1"),
        ("claude-write", "/Users/dev/omnigent/docs/notes.md|W|4/-"),
        ("claude-notebook", "/Users/dev/analysis.ipynb|M|2/0"),
        ("devin-edit", "/repo/app.py|M|1/1"),
        ("claude-edit-cut", "SESSION|M|-/-"),
        (
            "codex-apply-patch-cut",
            "R/a.rs|M|1/1; R/big.rs|C|-/-; R/z.rs|_|-/-",
        ),
        (
            "policy-apply-patch",
            "R/new.rs|C|1/0; R/old.rs|D|0/2; R/main.rs|M|1/1",
        ),
        ("claude-bash", ""),
    ] {
        let want = want
            .replace("SESSION", SESSION_RS)
            .replace("R/", "/repo/src/");
        let got = fmt_changes(&card(&shapes[label], "conv_a").permissions.file_changes);
        assert_eq!(got, want, "{label}");
    }
    let edit = card(&shapes["claude-edit"], "conv_a");
    let prefix = format!("Edit({{\n  \"file_path\": \"{SESSION_RS}\"");
    assert!(edit.tool_input.unwrap().starts_with(&prefix));
    assert_eq!(
        format_preview(r#"{"a": [], "b": { "c": "x"}}"#).as_deref(),
        Some("{\n  \"a\": [],\n  \"b\": {\n    \"c\": \"x\"\n  }\n}")
    );
    assert!(format_preview(&"[".repeat(50_000)).unwrap().len() < 50_000 * 200);
}

#[test]
fn line_diff_counts_multi_edit_notebook_and_patch_shapes() {
    let edit = |old: &str, new: &str| {
        let j = json!({"file_path": "/f", "old_string": old, "new_string": new});
        tool_changes(&format!("Edit({j})"))
    };
    for (old, new, want) in [
        ("a\nb", "a\nb\n", "/f|M|1/0"),
        ("a\nx\nb\nc\n", "a\ny\nb\nz\nc\n", "/f|M|2/1"),
    ] {
        assert_eq!(edit(old, new), want);
    }
    let lines = |m: &str| {
        (0..600)
            .map(|i| format!("{m}{i}"))
            .collect::<Vec<_>>()
            .join("\n")
    };
    assert_eq!(edit(&lines("o"), &lines("n")), "/f|M|600/600");
    let leg = r#"{"file_changes":[{"path":"  "}],"file_edit":{"tool_name":"Edit","tool_input":{"file_path":"src/file","old_string":"old","new_string":"new"}}}"#;
    assert_eq!(req_changes(&json_str(leg)), "src/file|M|1/1");
    let multi = r#"MultiEdit({"file_path":"/a","edits":[{"old_string":"x","new_string":"y"},{"old_string":"same","new_string":"same"}]})"#;
    assert_eq!(tool_changes(multi), "/a|M|1/1");
    let nb = json!({"notebook_path": "/n.ipynb", "new_source": "a\nb\n", "edit_mode": "insert"});
    assert_eq!(
        tool_changes(&format!("NotebookEdit({nb})")),
        "/n.ipynb|M|2/0"
    );
    let entries = r#"{"fileChanges":{"/add":{"add":{"content":"one\ntwo\n"}},"/del":{"delete":{"content":"one\n"}},"/upd":{"update":{"unified_diff":"--- a\n+++ b\n+new\n-old\n"}},"/none":{}}}"#;
    let codex = json!({"phase": "codex_apply_patch_approval", "content_preview": entries});
    assert_eq!(
        req_changes(&codex),
        "/add|C|2/0; /del|D|0/1; /none|_|-/-; /upd|M|1/1"
    );
}
