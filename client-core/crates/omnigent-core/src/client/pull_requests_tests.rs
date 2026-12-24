//! The right panel's server reads: stored pull requests and panel features.

use super::SessionError;
use super::pull_requests::{PanelFeatures, PullRequestStatus};
use super::test_support::{RouteTransport, connected, query_value, run};

const PATH: &str = "/v1/sessions/conv_a/pull-requests";

#[test]
fn panel_features_and_session_pull_requests_contracts() {
    let f1 = r#"{"session_pull_requests":true,"comment_anchor_metadata":true,"features":{"workspace_content_search":true,"agent_browser_devtools":true}}"#;
    let f2 = r#"{"single_user":true}"#;
    let f3 = r#"{"session_journal":true,"features":{"workflows":true}}"#;
    let f4 = r#"{"session_journal":true,"features":{"workflows":false}}"#;
    let core = connected(RouteTransport::local());
    core.transport()
        .queue_ok("GET", "/v1/info", [f1, f2, f3, f4]);

    let feat = run(core.panel_features()).unwrap();
    assert!(feat.content_search && feat.pull_requests && !feat.host_pull_requests);
    assert!(feat.comment_anchors && !feat.session_journal && feat.agent_browser_devtools);
    assert_eq!(run(core.panel_features()), Ok(PanelFeatures::default()));
    assert!(run(core.panel_features()).unwrap().session_journal);
    assert!(!run(core.panel_features()).unwrap().session_journal);

    let url = "https://github.com/o/r/pull/1";
    let p1 = r#"{"object":"list","data":[{"url":"https://github.com/o/r/pull/1","host":"github.com","repository":"o/r","number":1,"title":"Fix login","relationship":"created","provider":"github","provider_display":{"display_name":"GitHub"},"state":"OPEN","is_draft":true,"state_checked_at":1700000000.5,"first_seen_at":1,"last_seen_at":2}],"last_id":"https://github.com/o/r/pull/1","has_more":true,"synced":false}"#;
    let p2 = r#"{"object":"list","data":[{"url":"https://github.com/o/r/pull/2","host":"github.com","repository":"o/r","number":2,"title":" ","relationship":"inferred","state":"MERGED"},{"url":"https://gitlab.example.com/o/r/-/merge_requests/3","host":"gitlab.example.com","repository":"o/r","number":3,"relationship":"attached","state":null,"provider":"gitlab","provider_display":{"display_name":"GitLab","number_prefix":"!"}}],"last_id":"https://github.com/o/r/pull/3","has_more":false,"synced":true}"#;
    let empty = r#"{"object":"list","data":[],"has_more":false}"#;
    let bad = r#"{"data":[],"has_more":true,"last_id":null}"#;
    let api = core.transport();
    api.queue_ok("GET", PATH, [p1, p2])
        .on_ok("DELETE", PATH, empty)
        .ok(PATH, bad);

    let list = run(core.session_pull_requests("conv_a")).unwrap();
    let [a, b, c] = list.pull_requests.as_slice() else {
        panic!("three PRs")
    };
    assert!(list.synced && a.number == 1 && a.status == PullRequestStatus::Draft);
    assert_eq!(a.state_checked_at, Some(1_700_000_000.5));
    assert!(a.title.as_deref() == Some("Fix login") && a.number_prefix == "#");
    assert!(b.title.is_none() && b.status == PullRequestStatus::Merged);
    assert!(c.status == PullRequestStatus::Unknown && c.number_prefix == "!");
    let reqs = api.taken();
    let reads: Vec<_> = reqs.iter().filter(|r| r.url.contains(PATH)).collect();
    assert_eq!(query_value(reads[0], "limit").as_deref(), Some("100"));
    assert_eq!(query_value(reads[1], "after").as_deref(), Some(url));
    assert_eq!(
        PullRequestStatus::of(Some("CLOSED"), true),
        PullRequestStatus::Closed
    );
    assert_eq!(run(core.unlink_session_pull_request("conv_a", url)), Ok(()));
    assert_eq!(query_value(&api.writes()[0], "url").as_deref(), Some(url));
    let bad_p = run(core.session_pull_requests("conv_a"));
    assert_eq!(bad_p, Err(SessionError::InvalidPagination));
}
