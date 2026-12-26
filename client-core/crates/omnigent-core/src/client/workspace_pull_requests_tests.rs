//! The session's feature- and capability-gated pull request route and comment publication decoding.

use super::pull_request_detail::decode_comment;
use super::test_support::prelude::*;
use crate::http::HttpHeader;

type Core = ClientCore<RouteTransport>;
const PREFIX: &str =
    "/v1/sessions/conv_a/workspace/omnigent.api.workspace.v1alpha1.WorkspaceService/";
const LEGACY: &str = "/v1/sessions/conv_a/resources/github";
const ENABLED: &str = r#"{"features":{"pull_requests_v2":true,"workspace_sidebar_v2":true,"workspace_api_server_access":true}}"#;
const READS: &str = "GetPullRequest ListPullRequestFiles GetPullRequestDiff ListPullRequestCommits ListReviewThreads ListReviewThreadComments";
const URL: &str = "https://example.org/o/r/pull/7";

fn caps(list: &str) -> String {
    json!({"capabilities": list.split_whitespace().collect::<Vec<_>>()}).to_string()
}

fn host_pr_core() -> Core {
    let c = core_ok("/v1/info", ENABLED);
    run(c.panel_features()).unwrap();
    c.transport()
        .on_ok("POST", &format!("{PREFIX}GetCapabilities"), caps(READS));
    c
}

#[test]
fn host_gated_pull_request_info_and_comment_publication_decoding() {
    let c = host_pr_core();
    c.transport().queue_ok(
        "POST",
        &format!("{PREFIX}GetPullRequest"),
        [r#"{"payload":{"available":false}}"#],
    );
    let info_ok = run(c.pull_request_info("conv_a", Some(URL))).is_ok();
    let calls = c.transport().taken();
    let hdr = HttpHeader::new("Connect-Protocol-Version", "1");

    let mut item = json_str(
        r#"{"database_id":7,"viewer_did_author":false,"can_delete":true,"can_update":true,"can_react":true,"reactions":[]}"#,
    );
    let first = decode_comment(item.as_object().unwrap())
        .unwrap()
        .publication
        .unwrap();
    item["viewer_did_author"] = true.into();
    item["database_id"] = json!(1_u64 << 53);

    asserts! {
        info_ok;
        calls.iter().filter(|r| r.url.contains(PREFIX)).all(|r| r.headers.contains(&hdr));
        !calls.iter().any(|r| r.url.contains(LEGACY));
        !first.can_delete; !first.can_edit; first.can_react;
        decode_comment(item.as_object().unwrap()).unwrap().publication.is_none();
    }
}
