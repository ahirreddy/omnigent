//! The right panel's server reads: stored pull requests and panel features.

use futures::executor::block_on;

use super::SessionError;
use super::pull_requests::{PanelFeatures, PullRequestStatus};
use super::test_support::{Reply, RouteTransport, connected, query_value};

const PATH: &str = "/v1/sessions/conv_a/pull-requests";

#[test]
fn panel_features_read_info_and_gate_journal_on_workflows() {
    let core = connected(RouteTransport::local());
    core.transport().enqueue(
        "GET",
        "/v1/info",
        vec![
            Reply::json(200, r#"{"session_pull_requests":true,"comment_anchor_metadata":true,"features":{"workspace_content_search":true,"agent_browser_devtools":true}}"#),
            Reply::json(200, r#"{"single_user":true}"#),
            Reply::json(200, r#"{"session_journal":true,"features":{"workflows":true}}"#),
            Reply::json(200, r#"{"session_journal":true,"features":{"workflows":false}}"#),
        ],
    );
    assert_eq!(
        block_on(core.panel_features()),
        Ok(PanelFeatures {
            content_search: true,
            pull_requests: true,
            host_pull_requests: false,
            comment_anchors: true,
            session_journal: false,
            agent_browser_devtools: true,
        })
    );
    assert_eq!(
        block_on(core.panel_features()),
        Ok(PanelFeatures::default())
    );
    assert!(block_on(core.panel_features()).unwrap().session_journal);
    assert!(!block_on(core.panel_features()).unwrap().session_journal);
}

#[test]
fn session_pull_requests_paginate_decode_and_unlink() {
    let transport = RouteTransport::local();
    transport.respond(
        Some("GET"),
        PATH,
        None,
        Reply::json(200, r#"{"object":"list","data":[{"url":"https://github.com/o/r/pull/1","host":"github.com","repository":"o/r","number":1,"title":"Fix login","relationship":"created","provider":"github","provider_display":{"display_name":"GitHub"},"state":"OPEN","is_draft":true,"state_checked_at":1700000000.5,"first_seen_at":1,"last_seen_at":2}],"last_id":"https://github.com/o/r/pull/1","has_more":true,"synced":false}"#),
    );
    transport.respond(
        Some("GET"),
        PATH,
        Some("https://github.com/o/r/pull/1"),
        Reply::json(200, r#"{"object":"list","data":[{"url":"https://github.com/o/r/pull/2","host":"github.com","repository":"o/r","number":2,"title":" ","relationship":"inferred","state":"MERGED"},{"url":"https://gitlab.example.com/o/r/-/merge_requests/3","host":"gitlab.example.com","repository":"o/r","number":3,"relationship":"attached","state":null,"provider":"gitlab","provider_display":{"display_name":"GitLab","number_prefix":"!"}}],"last_id":"https://github.com/o/r/pull/3","has_more":false,"synced":true}"#),
    );
    transport.respond(
        Some("DELETE"),
        PATH,
        None,
        Reply::json(200, r#"{"object":"list","data":[],"has_more":false}"#),
    );
    let core = connected(transport);
    let list = block_on(core.session_pull_requests("conv_a")).unwrap();
    assert!(list.synced);
    let first = &list.pull_requests[0];
    assert_eq!(
        (first.number, first.status, first.state_checked_at),
        (1, PullRequestStatus::Draft, Some(1_700_000_000.5))
    );
    assert_eq!(
        (first.title.as_deref(), first.number_prefix.as_str()),
        (Some("Fix login"), "#")
    );
    assert_eq!(
        (
            list.pull_requests[1].title.as_deref(),
            list.pull_requests[1].status
        ),
        (None, PullRequestStatus::Merged)
    );
    assert_eq!(
        (
            list.pull_requests[2].status,
            list.pull_requests[2].number_prefix.as_str()
        ),
        (PullRequestStatus::Unknown, "!")
    );
    let requests = core.transport().taken();
    let reads: Vec<_> = requests.iter().filter(|r| r.url.contains(PATH)).collect();
    assert_eq!(
        (
            query_value(reads[0], "limit").as_deref(),
            query_value(reads[1], "after").as_deref()
        ),
        (Some("100"), Some("https://github.com/o/r/pull/1"))
    );

    assert_eq!(
        PullRequestStatus::of(Some("CLOSED"), true),
        PullRequestStatus::Closed
    );
    let url = "https://github.com/o/r/pull/1";
    assert_eq!(
        block_on(core.unlink_session_pull_request("conv_a", url)),
        Ok(())
    );
    assert_eq!(
        query_value(&core.transport().writes()[0], "url").as_deref(),
        Some(url)
    );
    core.transport()
        .ok(PATH, r#"{"data":[],"has_more":true,"last_id":null}"#);
    assert_eq!(
        block_on(core.session_pull_requests("conv_a")),
        Err(SessionError::InvalidPagination)
    );
}
