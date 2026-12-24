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
    let ct = "application/connect+json";
    let mk = |t: &&str| Reply::Typed {
        status: 200,
        content_type: ct.into(),
        body: stream(t),
    };
    let replies = texts.iter().map(mk).collect();
    c.transport()
        .enqueue("POST", &format!("{PREFIX}{method}"), replies);
}

#[test]
fn comparison_capabilities_and_committed_and_working_file_reads() {
    let c = connected(RouteTransport::local());
    let caps_b = r#"{"capabilities":["ReadFile","ReadBaseFile","ListWorkingCopyChanges","ListRepositoryRefs"]}"#;
    let feat = r#"{"features":{"workspace_api_server_access":true}}"#;
    c.transport().queue_ok("GET", "/v1/info", ["{}", feat]);
    assert!(
        !run(c.comparison_capabilities(SESSION))
            .unwrap()
            .branch_point
    );
    rpc(&c, "GetCapabilities", caps_b);
    let caps = run(c.comparison_capabilities(SESSION)).unwrap();
    assert!(caps.branch_point && !caps.revisions && !caps.suggestions.refs);
    let rev_b = r#"{"base":{"kind":"COMPARISON_KIND_REVISIONS","base":"base-oid","head":"head-oid","baseDisplay":"base","headDisplay":"topic"},"files":[{"path":"a.md","status":"CHANGE_STATUS_MODIFIED","baseObject":"old-blob","committed":{"object":"new-blob"},"linesAdded":"1"}]}"#;
    rpc(&c, "ListWorkingCopyChanges", rev_b);
    let snap = run(c.workspace_comparison(SESSION, Some(("base", "topic")))).unwrap();
    assert!(snap.changes.totals().lines_added == 1 && snap.title == "base → topic");
    q_stream(&c, "ReadBaseFile", &["old", "new"]);
    let file = |s, p| run(c.comparison_file(SESSION, s, p));
    let got = file(&snap, "a.md").unwrap();
    assert!(got.before.as_deref() == Some("old") && got.after.as_deref() == Some("new"));
    let taken = c.transport().taken();
    let calls: Vec<_> = taken.iter().filter(|r| r.url.contains(PREFIX)).collect();
    let want_cmp = json!({"comparison":{"kind":REF,"baseRevision":"base","headRevision":"topic"}});
    assert_eq!(body_json(calls[1]), want_cmp);
    let framed: Value = serde_json::from_slice(&calls[2].body.as_ref().unwrap()[5..]).unwrap();
    let want_f = json_str(r#"{"path":"a.md","commit":"base-oid","object":"old-blob"}"#);
    assert_eq!(framed, want_f);
    assert!(run(c.comparison_file("other", &snap, "a.md")).is_err());
    assert!(file(&snap, "unlisted").is_err());
    let wt_b = r#"{"base":{"kind":"COMPARISON_KIND_BRANCH_POINT","base":"b","head":"h","reference":"main"},"files":[{"path":"new.txt","status":1,"workingKind":1},{"path":"link","status":1,"workingKind":2},{"path":"gone","status":3,"baseObject":"old"},{"path":"blob","status":1,"binary":true}]}"#;
    rpc(&c, "ListWorkingCopyChanges", wt_b);
    let wt = run(c.workspace_comparison(SESSION, None)).unwrap();
    q_stream(&c, "ReadFile", &["new"]);
    rpc(&c, "ReadLinkText", r#"{"target":"Li9maWxl"}"#);
    q_stream(&c, "ReadBaseFile", &["old"]);
    assert_eq!(file(&wt, "new.txt").unwrap().after.as_deref(), Some("new"));
    assert_eq!(file(&wt, "link").unwrap().after.as_deref(), Some("./file"));
    let gone = file(&wt, "gone").unwrap();
    assert!(gone.after.is_none() && gone.before.is_some());
    assert!(matches!(file(&wt, "blob"), Err(E::Rejected { .. })));
    c.disconnect();
    assert!(matches!(file(&snap, "a.md"), Err(E::NotConnected)));
}

#[test]
fn comparison_stream_framing_baseline_validation_and_suggestions() {
    assert_eq!(decode_text(&stream("λ\n")).unwrap(), "λ\n");
    let no_data = frame(0, &json_str(r#"{"metadata":{"size":"1"}}"#));
    let mut broken = stream("ok");
    broken.push(0);
    let trunc = frame(
        0,
        &json_str(r#"{"metadata":{"size":"4","truncated":true}}"#),
    );
    let end = frame(2, &json!({}));
    let bads = [
        no_data.clone(),
        [no_data, end.clone()].concat(),
        broken,
        [trunc, end].concat(),
    ];
    for bad in bads {
        assert!(decode_text(&bad).is_err());
    }
    let ch = json_str(r#"{"error":{"code":"failed_precondition","message":"The file changed."}}"#);
    assert!(
        decode_text(&frame(2, &ch))
            .unwrap_err()
            .to_string()
            .contains("file changed")
    );
    let c = connected(RouteTransport::local());
    let cmp = |revs| run(c.workspace_comparison(SESSION, revs));
    assert!(cmp(Some(("-bad", ""))).is_err());
    assert!(!c.transport().taken().iter().any(|r| r.url.contains(PREFIX)));
    rpc(
        &c,
        "ListWorkingCopyChanges",
        r#"{"base":{"kind":1,"base":"b","head":"h"}}"#,
    );
    assert!(cmp(None).is_err());
    let no_hist = r#"{"base":{"unavailable":{"problem":"COMPARISON_PROBLEM_NO_COMMON_HISTORY"}}}"#;
    rpc(&c, "ListWorkingCopyChanges", no_hist);
    assert!(
        cmp(None)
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
    let refs = run(c.comparison_suggestions(SESSION, false)).unwrap();
    let commits = run(c.comparison_suggestions(SESSION, true)).unwrap();
    assert!(refs.len() == 2 && commits[0].subject == "Update docs");
}
