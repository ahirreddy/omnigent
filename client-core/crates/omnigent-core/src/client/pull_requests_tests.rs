//! The right panel's server reads: stored pull requests and panel features.

use super::pull_requests::{PanelFeatures, PullRequestStatus as S};
use crate::client::test_support::prelude::*;
const PATH: &str = "/v1/sessions/conv_a/pull-requests";

#[test]
fn panel_features_and_session_pull_requests_contracts() {
    let url = "https://github.com/o/r/pull/1";
    let c = core_queue_ok(
        "GET",
        "/v1/info",
        [
            r#"{"session_pull_requests":true,"comment_anchor_metadata":true,"features":{"workspace_content_search":true,"agent_browser_devtools":true}}"#,
            r#"{"single_user":true}"#,
            r#"{"session_journal":true,"features":{"workflows":true}}"#,
            r#"{"session_journal":true,"features":{"workflows":false}}"#,
        ],
    );
    let (f1, f2, f3, f4) = (
        run(c.panel_features()).unwrap(),
        run(c.panel_features()),
        run(c.panel_features()).unwrap().session_journal,
        run(c.panel_features()).unwrap().session_journal,
    );
    let api = c.transport();
    api.queue_ok("GET", PATH, [
        r#"{"object":"list","data":[{"url":"https://github.com/o/r/pull/1","host":"github.com","repository":"o/r","number":1,"title":"Fix login","relationship":"created","provider":"github","provider_display":{"display_name":"GitHub"},"state":"OPEN","is_draft":true,"state_checked_at":1700000000.5,"first_seen_at":1,"last_seen_at":2}],"last_id":"https://github.com/o/r/pull/1","has_more":true,"synced":false}"#,
        r#"{"object":"list","data":[{"url":"https://github.com/o/r/pull/2","host":"github.com","repository":"o/r","number":2,"title":" ","relationship":"inferred","state":"MERGED"},{"url":"https://gitlab.example.com/o/r/-/merge_requests/3","host":"gitlab.example.com","repository":"o/r","number":3,"relationship":"attached","state":null,"provider":"gitlab","provider_display":{"display_name":"GitLab","number_prefix":"!"}}],"last_id":"https://github.com/o/r/pull/3","has_more":false,"synced":true}"#,
    ]).on_ok("DELETE", PATH, r#"{"object":"list","data":[],"has_more":false}"#)
      .ok(PATH, r#"{"data":[],"has_more":true,"last_id":null}"#);
    let list = run(c.session_pull_requests("conv_a")).unwrap();
    let [a, b, d] = list.pull_requests.as_slice() else {
        panic!("three PRs")
    };
    let reqs = api.taken();
    let reads: Vec<_> = reqs.iter().filter(|r| r.url.contains(PATH)).collect();
    let unlinked = run(c.unlink_session_pull_request("conv_a", url));
    asserts! {
        f1.content_search && f1.pull_requests && !f1.host_pull_requests && f1.comment_anchors && !f1.session_journal && f1.agent_browser_devtools;
        f3 && !f4 && list.synced;
    }
    eqs! {
        (f2, a.number, a.status, a.state_checked_at, a.title.as_deref(), a.number_prefix.as_str()) => (Ok(PanelFeatures::default()), 1, S::Draft, Some(1_700_000_000.5), Some("Fix login"), "#");
        (b.title.as_deref(), b.status, d.status, d.number_prefix.as_str(), S::of(Some("CLOSED"), true)) => (None, S::Merged, S::Unknown, "!", S::Closed);
        (query_value(reads[0], "limit").as_deref(), query_value(reads[1], "after").as_deref(), unlinked, query_value(&api.writes()[0], "url").as_deref(), run(c.session_pull_requests("conv_a"))) => (Some("100"), Some(url), Ok(()), Some(url), Err(SessionError::InvalidPagination));
    }
}
