//! Workspace comparison requests, immutable blob reads and content stream integrity.

use base64::Engine as _;
use serde_json::{Value, json};

use super::test_support::{Reply, RouteTransport, body_json, connected, json_str, run};
use super::workspace_connect::decode_text;
use super::{ClientCore, SessionError as E};

const SESSION: &str = "conv_a";
const PREFIX: &str =
    "/v1/sessions/conv_a/workspace/omnigent.api.workspace.v1alpha1.WorkspaceService/";
const REF: &str = "COMPARISON_KIND_REVISIONS";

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
        json!({"metadata":{"size":text.len().to_string(),"encoding":"CONTENT_ENCODING_UTF8"}});
    let data = json!({"data":base64::engine::general_purpose::STANDARD.encode(text)});
    [frame(0, &meta), frame(0, &data), frame(2, &json!({}))].concat()
}
fn q_stream(c: &ClientCore<RouteTransport>, method: &str, texts: &[&str]) {
    let mk = |t: &&str| Reply::Typed {
        status: 200,
        content_type: "application/connect+json".into(),
        body: stream(t),
    };
    c.transport().enqueue(
        "POST",
        &format!("{PREFIX}{method}"),
        texts.iter().map(mk).collect(),
    );
}

#[test]
fn comparison_capabilities_reads_and_working_copy() {
    let c = connected(RouteTransport::local());
    let caps_b = r#"{"capabilities":["ReadFile","ReadBaseFile","ListWorkingCopyChanges","ListRepositoryRefs"]}"#;
    c.transport().queue_ok(
        "GET",
        "/v1/info",
        ["{}", r#"{"features":{"workspace_api_server_access":true}}"#],
    );
    assert!(
        !run(c.comparison_capabilities(SESSION))
            .unwrap()
            .branch_point
    );
    rpc(&c, "GetCapabilities", caps_b);
    let caps = run(c.comparison_capabilities(SESSION)).unwrap();
    assert!(caps.branch_point && !caps.revisions);
    let rev_b = r#"{"base":{"kind":"COMPARISON_KIND_REVISIONS","base":"base-oid","head":"head-oid","baseDisplay":"base","headDisplay":"topic"},"files":[{"path":"a.md","status":"CHANGE_STATUS_MODIFIED","baseObject":"old-blob","committed":{"object":"new-blob"},"linesAdded":"1"}]}"#;
    rpc(&c, "ListWorkingCopyChanges", rev_b);
    let snap = run(c.workspace_comparison(SESSION, Some(("base", "topic")))).unwrap();
    assert!(snap.changes.totals().lines_added == 1 && snap.title == "base → topic");
    q_stream(&c, "ReadBaseFile", &["old", "new"]);
    let got = run(c.comparison_file(SESSION, &snap, "a.md")).unwrap();
    assert!(got.before.as_deref() == Some("old") && got.after.as_deref() == Some("new"));
    let taken = c.transport().taken();
    let calls: Vec<_> = taken.iter().filter(|r| r.url.contains(PREFIX)).collect();
    assert_eq!(
        body_json(calls[1]),
        json!({"comparison":{"kind":REF,"baseRevision":"base","headRevision":"topic"}})
    );
    let framed: Value = serde_json::from_slice(&calls[2].body.as_ref().unwrap()[5..]).unwrap();
    assert_eq!(
        framed,
        json_str(r#"{"path":"a.md","commit":"base-oid","object":"old-blob"}"#)
    );
    let wt_b = r#"{"base":{"kind":"COMPARISON_KIND_BRANCH_POINT","base":"b","head":"h","reference":"main"},"files":[{"path":"new.txt","status":1,"workingKind":1},{"path":"link","status":1,"workingKind":2},{"path":"gone","status":3,"baseObject":"old"},{"path":"blob","status":1,"binary":true}]}"#;
    rpc(&c, "ListWorkingCopyChanges", wt_b);
    let wt = run(c.workspace_comparison(SESSION, None)).unwrap();
    q_stream(&c, "ReadFile", &["new"]);
    rpc(&c, "ReadLinkText", r#"{"target":"Li9maWxl"}"#);
    q_stream(&c, "ReadBaseFile", &["old"]);
    assert_eq!(
        run(c.comparison_file(SESSION, &wt, "new.txt"))
            .unwrap()
            .after
            .as_deref(),
        Some("new")
    );
    assert_eq!(
        run(c.comparison_file(SESSION, &wt, "link"))
            .unwrap()
            .after
            .as_deref(),
        Some("./file")
    );
    assert!(
        run(c.comparison_file(SESSION, &wt, "gone"))
            .unwrap()
            .before
            .is_some()
    );
    assert!(matches!(
        run(c.comparison_file(SESSION, &wt, "blob")),
        Err(E::Rejected { .. })
    ));
}

#[test]
fn comparison_stream_framing_validation_and_suggestions() {
    assert_eq!(decode_text(&stream("λ\n")).unwrap(), "λ\n");
    let trunc = frame(
        0,
        &json_str(r#"{"metadata":{"size":"4","truncated":true}}"#),
    );
    assert!(decode_text(&[trunc, frame(2, &json!({}))].concat()).is_err());
    let ch = json_str(r#"{"error":{"code":"failed_precondition","message":"The file changed."}}"#);
    assert!(
        decode_text(&frame(2, &ch))
            .unwrap_err()
            .to_string()
            .contains("file changed")
    );
    let c = connected(RouteTransport::local());
    assert!(run(c.workspace_comparison(SESSION, Some(("-bad", "")))).is_err());
    rpc(
        &c,
        "ListWorkingCopyChanges",
        r#"{"base":{"unavailable":{"problem":"COMPARISON_PROBLEM_NO_COMMON_HISTORY"}}}"#,
    );
    assert!(
        run(c.workspace_comparison(SESSION, None))
            .unwrap_err()
            .to_string()
            .contains("no common history")
    );
    rpc(&c, "ListRepositoryRefs", r#"{"refs":["main","topic"]}"#);
    rpc(
        &c,
        "ListBranchCommits",
        r#"{"commits":[{"object":"123","subject":"Update docs"}]}"#,
    );
    assert_eq!(
        run(c.comparison_suggestions(SESSION, false)).unwrap().len(),
        2
    );
    assert_eq!(
        run(c.comparison_suggestions(SESSION, true)).unwrap()[0].subject,
        "Update docs"
    );
}
