//! The session's feature- and capability-gated pull request route.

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
fn host_gated_pull_request_info_routes_through_workspace_service() {
    let c = host_pr_core();
    c.transport().queue_ok(
        "POST",
        &format!("{PREFIX}GetPullRequest"),
        [r#"{"payload":{"available":false}}"#],
    );
    let info_ok = run(c.pull_request_info("conv_a", Some(URL))).is_ok();
    let calls = c.transport().taken();
    let hdr = HttpHeader::new("Connect-Protocol-Version", "1");

    asserts! {
        info_ok;
        calls.iter().filter(|r| r.url.contains(PREFIX)).all(|r| r.headers.contains(&hdr));
        !calls.iter().any(|r| r.url.contains(LEGACY));
    }
}
