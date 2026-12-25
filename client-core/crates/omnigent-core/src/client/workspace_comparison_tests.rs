//! Workspace comparison requests, immutable blob reads and content stream integrity.

use super::test_support::prelude::*;
use super::workspace_connect::decode_text;
use SessionError as E;
use base64::Engine as _;
const SESSION: &str = "conv_a";
const PREFIX: &str =
    "/v1/sessions/conv_a/workspace/omnigent.api.workspace.v1alpha1.WorkspaceService/";
fn rpc(c: &ClientCore<RouteTransport>, method: &str, body: &str) {
    c.transport()
        .queue_ok("POST", &format!("{PREFIX}{method}"), [body]);
}
pub(super) fn frame(flag: u8, value: &Value) -> Vec<u8> {
    let body = value.to_string();
    let mut bytes = vec![flag];
    bytes.extend(u32::try_from(body.len()).unwrap().to_be_bytes());
    bytes.extend(body.bytes());
    bytes
}
fn stream(text: &str) -> Vec<u8> {
    let meta =
        json!({"metadata": {"size": text.len().to_string(), "encoding": "CONTENT_ENCODING_UTF8"}});
    let data = json!({"data": base64::engine::general_purpose::STANDARD.encode(text)});
    [frame(0, &meta), frame(0, &data), frame(2, &json!({}))].concat()
}
fn q_stream(c: &ClientCore<RouteTransport>, method: &str, texts: &[&str]) {
    let replies = texts
        .iter()
        .map(|t| Reply::Typed {
            status: 200,
            content_type: "application/connect+json".into(),
            body: stream(t),
        })
        .collect();
    c.transport()
        .enqueue("POST", &format!("{PREFIX}{method}"), replies);
}

#[test]
fn comparison_capabilities_reads_and_working_copy() {
    let c = core_queue_ok(
        "GET",
        "/v1/info",
        ["{}", r#"{"features":{"workspace_api_server_access":true}}"#],
    );
    let off = run(c.comparison_capabilities(SESSION))
        .unwrap()
        .branch_point;
    rpc(
        &c,
        "GetCapabilities",
        r#"{"capabilities":["ReadFile","ReadBaseFile","ListWorkingCopyChanges","ListRepositoryRefs"]}"#,
    );
    let caps = run(c.comparison_capabilities(SESSION)).unwrap();
    rpc(
        &c,
        "ListWorkingCopyChanges",
        r#"{"base":{"kind":"COMPARISON_KIND_REVISIONS","base":"base-oid","head":"head-oid","baseDisplay":"base","headDisplay":"topic"},"files":[{"path":"a.md","status":"CHANGE_STATUS_MODIFIED","baseObject":"old-blob","committed":{"object":"new-blob"},"linesAdded":"1"}]}"#,
    );
    let snap = run(c.workspace_comparison(SESSION, Some(("base", "topic")))).unwrap();
    q_stream(&c, "ReadBaseFile", &["old", "new"]);
    let got = run(c.comparison_file(SESSION, &snap, "a.md")).unwrap();
    let taken = c.transport().taken();
    let calls: Vec<_> = taken.iter().filter(|r| r.url.contains(PREFIX)).collect();
    let framed: Value = serde_json::from_slice(&calls[2].body.as_ref().unwrap()[5..]).unwrap();
    rpc(
        &c,
        "ListWorkingCopyChanges",
        r#"{"base":{"kind":"COMPARISON_KIND_BRANCH_POINT","base":"b","head":"h","reference":"main"},"files":[{"path":"new.txt","status":1,"workingKind":1},{"path":"link","status":1,"workingKind":2},{"path":"gone","status":3,"baseObject":"old"},{"path":"blob","status":1,"binary":true}]}"#,
    );
    let wt = run(c.workspace_comparison(SESSION, None)).unwrap();
    q_stream(&c, "ReadFile", &["new"]);
    rpc(&c, "ReadLinkText", r#"{"target":"Li9maWxl"}"#);
    q_stream(&c, "ReadBaseFile", &["old"]);
    let (f_new, f_link, f_gone, f_blob) = (
        run(c.comparison_file(SESSION, &wt, "new.txt"))
            .unwrap()
            .after,
        run(c.comparison_file(SESSION, &wt, "link")).unwrap().after,
        run(c.comparison_file(SESSION, &wt, "gone")).unwrap().before,
        run(c.comparison_file(SESSION, &wt, "blob")),
    );
    asserts! { !off; caps.branch_point && !caps.revisions; snap.changes.totals().lines_added == 1 && snap.title == "base → topic"; got.before.as_deref() == Some("old") && got.after.as_deref() == Some("new"); f_gone.is_some(); }
    chk! { f_blob => Err(E::Rejected { .. }); }
    eqs! {
        (body_json(calls[1]), framed) => (json!({"comparison": {"kind": "COMPARISON_KIND_REVISIONS", "baseRevision": "base", "headRevision": "topic"}}), json!({"path": "a.md", "commit": "base-oid", "object": "old-blob"}));
        (f_new.as_deref(), f_link.as_deref()) => (Some("new"), Some("./file"));
    }
}

#[test]
fn comparison_stream_framing_validation_and_suggestions() {
    let trunc = frame(0, &json!({"metadata": {"size": "4", "truncated": true}}));
    let ch = json!({"error": {"code": "failed_precondition", "message": "The file changed."}});
    let c = core_local();
    let bad_rev = run(c.workspace_comparison(SESSION, Some(("-bad", ""))));
    rpc(
        &c,
        "ListWorkingCopyChanges",
        r#"{"base":{"unavailable":{"problem":"COMPARISON_PROBLEM_NO_COMMON_HISTORY"}}}"#,
    );
    let no_hist = run(c.workspace_comparison(SESSION, None))
        .unwrap_err()
        .to_string();
    rpc(&c, "ListRepositoryRefs", r#"{"refs":["main","topic"]}"#);
    rpc(
        &c,
        "ListBranchCommits",
        r#"{"commits":[{"object":"123","subject":"Update docs"}]}"#,
    );
    asserts! {
        decode_text(&[trunc, frame(2, &json!({}))].concat()).is_err();
        decode_text(&frame(2, &ch)).unwrap_err().to_string().contains("file changed");
        bad_rev.is_err() && no_hist.contains("no common history");
    }
    eqs! {
        (decode_text(&stream("λ\n")).unwrap().as_str(), run(c.comparison_suggestions(SESSION, false)).unwrap().len(), run(c.comparison_suggestions(SESSION, true)).unwrap()[0].subject.as_str()) => ("λ\n", 2, "Update docs");
    }
}
