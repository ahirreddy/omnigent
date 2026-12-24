//! File change extraction, line diff counting, and preview re-indentation tests.

use serde_json::{Value, json};

use super::changes::format_preview;
use super::tests::{card, params, pstr};
use super::*;
use crate::client::test_support::{fixture_json, json_str};
use FileChangeKind::{Create, Delete, Modify, Write};

const SESSION_RS: &str = "/Users/dev/omnigent/client-core/crates/omnigent-core/src/auth/session.rs";

fn fmt_changes(files: &[FileChange]) -> String {
    let opt = |n: Option<u32>| n.map_or_else(|| "-".into(), |count| count.to_string());
    let one = |f: &FileChange| {
        let k = match f.kind {
            Some(Create) => "C",
            Some(Modify) => "M",
            Some(Delete) => "D",
            Some(Write) => "W",
            None => "_",
        };
        let (a, r) = (opt(f.lines_added), opt(f.lines_removed));
        format!("{}|{k}|{a}/{r}", f.path)
    };
    files.iter().map(one).collect::<Vec<_>>().join("; ")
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
    for row in [
        "claude-edit => SESSION|M|3/1",
        "claude-multiedit => /Users/dev/omnigent/README.md|M|2/1",
        "claude-write => /Users/dev/omnigent/docs/notes.md|W|4/-",
        "claude-notebook => /Users/dev/analysis.ipynb|M|2/0",
        "devin-edit => /repo/app.py|M|1/1",
        "claude-edit-cut => SESSION|M|-/-",
        "codex-apply-patch-cut => R/a.rs|M|1/1; R/big.rs|C|-/-; R/z.rs|_|-/-",
        "policy-apply-patch => R/new.rs|C|1/0; R/old.rs|D|0/2; R/main.rs|M|1/1",
        "claude-bash => ",
    ] {
        let (label, want) = row.split_once(" => ").unwrap();
        let want = want
            .replace("SESSION", SESSION_RS)
            .replace("R/", "/repo/src/");
        let got = fmt_changes(&card(&shapes[label], "conv_a").permissions.file_changes);
        assert_eq!(got, want, "{label}");
    }
    let edit = card(&shapes["claude-edit"], "conv_a");
    let prefix = format!("Edit({{\n  \"file_path\": \"{SESSION_RS}\"");
    assert_eq!(
        edit.message.as_deref(),
        Some("Claude wants to call **Edit**")
    );
    assert!(edit.tool_input.unwrap().starts_with(&prefix));
    let cut_in = card(&shapes["claude-edit-cut"], "conv_a")
        .tool_input
        .unwrap();
    assert!(cut_in.ends_with("let value_2)"));
    let cmd = pstr(
        r#"{"message":"Run?","command":"cargo test","content_preview":"{\"command\": \"cargo test\"}"}"#,
    );
    assert_eq!(cmd.tool_input, None);
    let fmt = format_preview(r#"{"a": [], "b": {   "c": "x { y"}}"#);
    let want = "{\n  \"a\": [],\n  \"b\": {\n    \"c\": \"x { y\"\n  }\n}";
    assert_eq!(fmt.as_deref(), Some(want));
    assert_eq!(format_preview("   "), None);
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
        ("a\nb\n", "a\nb", "/f|M|0/1"),
        ("same", "same", "/f|M|0/0"),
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
    let diff_str = |d: &str| {
        let ch = json!([{"path": "/f", "kind": "update", "diff": d}]);
        tool_changes(&json!({"name": "apply_patch", "arguments": {"changes": ch}}).to_string())
    };
    assert_eq!(diff_str("--- a\n+++ b\n+added\n"), "/f|M|1/0");
    assert_eq!(diff_str(""), "");
    let leg = r#"{"file_changes":[{"path":"  "}],"file_edit":{"tool_name":"Edit","tool_input":{"file_path":"src/file","old_string":"old","new_string":"new"}}}"#;
    assert_eq!(req_changes(&json_str(leg)), "src/file|M|1/1");
    let exp = r#"{"content_preview":"Edit({","file_changes":[{"path":"other","kind":"write","lines_added":3}]}"#;
    assert_eq!(req_changes(&json_str(exp)), "other|W|3/-");
    let multi = r#"MultiEdit({"file_path":"/a","edits":[{"old_string":"x","new_string":"y"},{"old_string":"same","new_string":"same"}]})"#;
    let cut = r#"MultiEdit({"file_path": "/a", "edits": [{"old_string": "x", "new_str"#;
    assert_eq!(tool_changes(multi), "/a|M|1/1");
    assert_eq!(tool_changes(cut), "/a|M|-/-");
    for (mode, want) in [
        ("replace", "2/-"),
        ("insert", "2/0"),
        ("delete", "0/-"),
        ("other", "-/-"),
    ] {
        let nb = json!({"notebook_path": "/n.ipynb", "new_source": "a\nb\n", "edit_mode": mode});
        let got = tool_changes(&format!("NotebookEdit({nb})"));
        assert_eq!(got, format!("/n.ipynb|M|{want}"));
    }
    for bad in [
        "Edit(not json)",
        r#"Edit({"old_string": "a", "new_string": "b"})"#,
        "free text (or not)",
    ] {
        assert_eq!(tool_changes(bad), "", "{bad}");
    }
    let write = json!({"name": "write", "arguments": r#"{"path":"/a","content":"x\n"}"#});
    assert_eq!(tool_changes(&write.to_string()), "/a|W|1/-");
    let ch = json_str(
        r#"[{"path":"/odd","kind":{"type":"brand_new"},"diff":"x"},{"path":"/s","kind":"add","diff":"one\n"},{"path":"/same","kind":{"type":"update"},"diff":"@@ -1 +1 @@\n unchanged\n"},{"path":"/moved","kind":{"type":"update","move_path":"/new"},"diff":"@@ -1 +1 @@\n x\n"}]"#,
    );
    let patch_s = json!({"name": "apply_patch", "arguments": {"changes": ch}}).to_string();
    assert_eq!(tool_changes(&patch_s), "/s|C|1/0; /moved|M|0/0");
    let entries = r#"{"fileChanges":{"/add":{"add":{"content":"one\ntwo\n"}},"/del":{"delete":{"content":"one\n"}},"/upd":{"update":{"unified_diff":"--- a\n+++ b\n+new\n-old\n"}},"/none":{}}}"#;
    let codex = json!({"phase": "codex_apply_patch_approval", "content_preview": entries});
    let want_c = "/add|C|2/0; /del|D|0/1; /none|_|-/-; /upd|M|1/1";
    assert_eq!(req_changes(&codex), want_c);
    let listed =
        r#"{"phase":"codex_apply_patch_approval","content_preview":"{}","files":["/listed","",7]}"#;
    assert_eq!(req_changes(&json_str(listed)), "/listed|_|-/-");
}
