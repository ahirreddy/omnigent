//! Workspace comparison requests, immutable blob reads and content stream integrity.
use base64::Engine as _;
use futures::executor::block_on;
use serde_json::{Value, json};

use super::test_support::{Reply, RouteTransport, body_json, connected};
use super::workspace_connect::decode_text;
use super::{ClientCore, SessionError};

const SESSION: &str = "conv_a";
const PREFIX: &str =
    "/v1/sessions/conv_a/workspace/omnigent.api.workspace.v1alpha1.WorkspaceService/";
const REF: &str = "COMPARISON_KIND_REVISIONS";

fn rpc(core: &ClientCore<RouteTransport>, method: &str, value: &Value) {
    core.transport().enqueue(
        "POST",
        &format!("{PREFIX}{method}"),
        vec![Reply::json(200, value.to_string())],
    );
}
pub(super) fn frame(flag: u8, value: &Value) -> Vec<u8> {
    let body = value.to_string();
    let mut bytes = vec![flag];
    bytes.extend(u32::try_from(body.len()).unwrap().to_be_bytes());
    bytes.extend(body.bytes());
    bytes
}
fn stream(text: &str) -> Vec<u8> {
    let mut bytes = frame(
        0,
        &json!({"metadata":{"size":text.len().to_string(),"encoding":"CONTENT_ENCODING_UTF8"}}),
    );
    bytes.extend(frame(
        0,
        &json!({"data":base64::engine::general_purpose::STANDARD.encode(text)}),
    ));
    bytes.extend(frame(2, &json!({})));
    bytes
}
fn streamed(text: &str) -> Reply {
    Reply::Typed {
        status: 200,
        content_type: "application/connect+json".into(),
        body: stream(text),
    }
}

#[test]
fn comparison_capabilities_require_server_and_host_grants() {
    let core = connected(RouteTransport::local());
    core.transport().enqueue(
        "GET",
        "/v1/info",
        vec![
            Reply::json(200, "{}"),
            Reply::json(200, r#"{"features":{"workspace_api_server_access":true}}"#),
        ],
    );
    assert!(
        !block_on(core.comparison_capabilities(SESSION))
            .unwrap()
            .branch_point
    );
    rpc(
        &core,
        "GetCapabilities",
        &json!({"capabilities":["ReadFile","ReadBaseFile","ListWorkingCopyChanges","ListRepositoryRefs"]}),
    );
    let caps = block_on(core.comparison_capabilities(SESSION)).unwrap();
    assert!(caps.branch_point && !caps.revisions && !caps.suggestions.refs);
}

#[test]
fn comparison_reads_both_committed_blobs_from_the_same_listing() {
    let core = connected(RouteTransport::local());
    rpc(
        &core,
        "ListWorkingCopyChanges",
        &json!({"base":{"kind":REF,"base":"base-oid","head":"head-oid","baseDisplay":"base","headDisplay":"topic"},
        "files":[{"path":"a.md","status":"CHANGE_STATUS_MODIFIED","baseObject":"old-blob","committed":{"object":"new-blob"},"linesAdded":"1"}]}),
    );
    let snap = block_on(core.workspace_comparison(SESSION, Some(("base", "topic")))).unwrap();
    assert_eq!(snap.changes.totals().lines_added, 1);
    assert_eq!(snap.title, "base → topic");
    core.transport().enqueue(
        "POST",
        &format!("{PREFIX}ReadBaseFile"),
        vec![streamed("old"), streamed("new")],
    );
    let content = block_on(core.comparison_file(SESSION, &snap, "a.md")).unwrap();
    assert_eq!(
        (content.before.as_deref(), content.after.as_deref()),
        (Some("old"), Some("new"))
    );
    let all = core.transport().taken();
    let calls: Vec<_> = all.iter().filter(|req| req.url.contains(PREFIX)).collect();
    assert_eq!(calls.len(), 3);
    assert_eq!(
        body_json(calls[0]),
        json!({"comparison":{"kind":REF,"baseRevision":"base","headRevision":"topic"}})
    );
    for (request, (commit, object)) in calls[1..]
        .iter()
        .zip([("base-oid", "old-blob"), ("head-oid", "new-blob")])
    {
        let body = request.body.as_ref().unwrap();
        assert_eq!(body[0], 0);
        assert_eq!(
            serde_json::from_slice::<Value>(&body[5..]).unwrap(),
            json!({"path":"a.md","commit":commit,"object":object})
        );
        assert!(
            request
                .headers
                .iter()
                .any(|h| h.name == "Content-Type" && h.value == "application/connect+json")
        );
    }
    assert!(block_on(core.comparison_file("other", &snap, "a.md")).is_err());
    assert!(block_on(core.comparison_file(SESSION, &snap, "unlisted")).is_err());
    assert_eq!(core.transport().taken().len(), all.len());
    core.disconnect();
    assert!(matches!(
        block_on(core.comparison_file(SESSION, &snap, "a.md")),
        Err(SessionError::NotConnected)
    ));
}

#[test]
fn comparison_reads_working_files_links_and_declines_binary_or_expired_objects() {
    let core = connected(RouteTransport::local());
    rpc(
        &core,
        "ListWorkingCopyChanges",
        &json!({"base":{"kind":"COMPARISON_KIND_BRANCH_POINT","base":"b","head":"h","reference":"main"},
        "files":[{"path":"new.txt","status":1,"workingKind":1},{"path":"link","status":1,"workingKind":2},
        {"path":"gone","status":3,"baseObject":"old"},{"path":"blob","status":1,"binary":true}]}),
    );
    let snap = block_on(core.workspace_comparison(SESSION, None)).unwrap();
    core.transport()
        .enqueue("POST", &format!("{PREFIX}ReadFile"), vec![streamed("new")]);
    rpc(&core, "ReadLinkText", &json!({"target":"Li9maWxl"}));
    core.transport().enqueue(
        "POST",
        &format!("{PREFIX}ReadBaseFile"),
        vec![streamed("old")],
    );
    assert_eq!(
        block_on(core.comparison_file(SESSION, &snap, "new.txt"))
            .unwrap()
            .after
            .as_deref(),
        Some("new")
    );
    assert_eq!(
        block_on(core.comparison_file(SESSION, &snap, "link"))
            .unwrap()
            .after
            .as_deref(),
        Some("./file")
    );
    rpc(&core, "ReadLinkText", &json!({}));
    assert!(block_on(core.comparison_file(SESSION, &snap, "link")).is_err());
    let gone = block_on(core.comparison_file(SESSION, &snap, "gone")).unwrap();
    assert!(gone.after.is_none() && gone.before.is_some());
    assert!(matches!(
        block_on(core.comparison_file(SESSION, &snap, "blob")),
        Err(SessionError::Rejected { .. })
    ));
}

#[test]
fn comparison_stream_requires_metadata_exact_size_and_end_status() {
    assert_eq!(decode_text(&stream("λ\n")).unwrap(), "λ\n");
    let no_data = frame(0, &json!({"metadata":{"size":"1"}}));
    assert!(decode_text(&no_data).is_err());
    assert!(decode_text(&[no_data, frame(2, &json!({}))].concat()).is_err());
    for (metadata, end) in [(json!({}), Value::Null), (Value::Null, json!({}))] {
        assert!(
            decode_text(&[frame(0, &json!({"metadata":metadata})), frame(2, &end)].concat())
                .is_err()
        );
    }
    let mut broken = stream("ok");
    broken.push(0);
    assert!(decode_text(&broken).is_err());
    assert!(
        decode_text(
            &[
                frame(0, &json!({"metadata":{"size":"4","truncated":true}})),
                frame(2, &json!({}))
            ]
            .concat()
        )
        .is_err()
    );
    assert!(
        decode_text(&frame(
            2,
            &json!({"error":{"code":"failed_precondition","message":"The file changed."}})
        ))
        .unwrap_err()
        .to_string()
        .contains("file changed")
    );
}

#[test]
fn comparison_refuses_wrong_baseline_and_preserves_suggestion_subjects() {
    let core = connected(RouteTransport::local());
    assert!(block_on(core.workspace_comparison(SESSION, Some(("-bad", "")))).is_err());
    assert!(
        !core
            .transport()
            .taken()
            .iter()
            .any(|r| r.url.contains(PREFIX))
    );
    rpc(
        &core,
        "ListWorkingCopyChanges",
        &json!({"base":{"kind":1,"base":"b","head":"h"}}),
    );
    assert!(block_on(core.workspace_comparison(SESSION, None)).is_err());
    rpc(
        &core,
        "ListWorkingCopyChanges",
        &json!({"base":{"unavailable":{"problem":"COMPARISON_PROBLEM_NO_COMMON_HISTORY"}}}),
    );
    assert!(
        block_on(core.workspace_comparison(SESSION, None))
            .unwrap_err()
            .to_string()
            .contains("no common history")
    );
    rpc(
        &core,
        "ListRepositoryRefs",
        &json!({"refs":["main","topic"]}),
    );
    rpc(
        &core,
        "ListBranchCommits",
        &json!({"commits":[{"object":"123","subject":"Update docs"}]}),
    );
    assert_eq!(
        block_on(core.comparison_suggestions(SESSION, false))
            .unwrap()
            .len(),
        2
    );
    assert_eq!(
        block_on(core.comparison_suggestions(SESSION, true)).unwrap()[0].subject,
        "Update docs"
    );
}
