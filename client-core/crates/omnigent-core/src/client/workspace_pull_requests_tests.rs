//! The session's feature- and capability-gated pull request route.

use futures::executor::block_on;
use serde_json::json;

use super::SessionError;
use super::test_support::{Reply, RouteTransport, body_json, connected};
use crate::http::HttpHeader;

const PREFIX: &str =
    "/v1/sessions/conv_a/workspace/omnigent.api.workspace.v1alpha1.WorkspaceService/";
const LEGACY: &str = "/v1/sessions/conv_a/resources/github";
const ENABLED: &str = r#"{"features":{"pull_requests_v2":true,"workspace_sidebar_v2":true,"workspace_api_server_access":true}}"#;
const READS: [&str; 6] = [
    "GetPullRequest",
    "ListPullRequestFiles",
    "GetPullRequestDiff",
    "ListPullRequestCommits",
    "ListReviewThreads",
    "ListReviewThreadComments",
];
const URL: &str = "https://example.org/o/r/pull/7";

#[test]
fn host_pull_request_requires_all_flags_and_all_page_reads() {
    let core = connected(RouteTransport::local());
    let grants = format!("{PREFIX}GetCapabilities");
    for missing in [
        "pull_requests_v2",
        "workspace_sidebar_v2",
        "workspace_api_server_access",
    ] {
        let mut info: serde_json::Value = serde_json::from_str(ENABLED).unwrap();
        info["features"][missing] = false.into();
        core.transport()
            .enqueue("GET", "/v1/info", vec![Reply::json(200, info.to_string())]);
        assert!(!block_on(core.panel_features()).unwrap().host_pull_requests);
        assert_eq!(
            block_on(core.pull_request_host_methods("conv_a")).unwrap(),
            Vec::<String>::new()
        );
    }
    assert!(
        !core
            .transport()
            .taken()
            .iter()
            .any(|r| r.url.contains(&grants))
    );
    core.transport()
        .enqueue("GET", "/v1/info", vec![Reply::json(200, ENABLED)]);
    assert!(block_on(core.panel_features()).unwrap().host_pull_requests);
    core.transport().enqueue(
        "POST",
        &grants,
        vec![
            Reply::json(200, json!({"capabilities":&READS[1..]}).to_string()),
            Reply::json(404, "{}"),
        ],
    );
    for _ in 0..2 {
        assert_eq!(
            block_on(core.pull_request_host_methods("conv_a")).unwrap(),
            Vec::<String>::new()
        );
        core.transport().enqueue(
            "GET",
            LEGACY,
            vec![Reply::json(200, r#"{"available":false}"#)],
        );
        assert!(block_on(core.pull_request_info("conv_a", Some(URL))).is_ok());
    }
}

#[test]
fn host_pull_request_uses_one_capability_decision_and_scoped_connect_bodies() {
    let core = connected(RouteTransport::local());
    core.transport()
        .enqueue("GET", "/v1/info", vec![Reply::json(200, ENABLED)]);
    block_on(core.panel_features()).unwrap();
    core.transport().enqueue(
        "POST",
        &format!("{PREFIX}GetCapabilities"),
        vec![Reply::json(200, json!({"capabilities":READS}).to_string())],
    );
    core.transport().enqueue(
        "POST",
        &format!("{PREFIX}GetPullRequest"),
        vec![Reply::json(200, r#"{"payload":{"available":false}}"#)],
    );
    assert!(block_on(core.pull_request_info("conv_a", Some(URL))).is_ok());
    assert!(matches!(
        block_on(core.host_resource_read_at(&format!("{LEGACY}/labels"), &[], &[])),
        Err(SessionError::Rejected { status: 501, .. })
    ));
    core.transport().enqueue(
        "POST",
        &format!("{PREFIX}ListReviewThreadComments"),
        vec![Reply::json(200, r#"{"payload":{"answer":true}}"#)],
    );
    let page = block_on(core.host_resource_read_at(
        &format!("{LEGACY}/review-threads/thread1/comments"),
        &[],
        &[("pr_url", URL.to_owned()), ("after", "page2".to_owned())],
    ))
    .unwrap();
    assert_eq!(page, json!({"answer":true}));
    let calls = core.transport().taken();
    let methods: Vec<_> = calls.iter().filter(|r| r.url.contains(PREFIX)).collect();
    assert_eq!(methods.len(), 3);
    assert!(methods.iter().all(|r| {
        r.method == "POST"
            && r.headers
                .contains(&HttpHeader::new("Connect-Protocol-Version", "1"))
    }));
    assert_eq!(body_json(methods[1]), json!({"pr_url":URL}));
    assert_eq!(
        body_json(methods[2]),
        json!({"pr_url":URL,"thread_id":"thread1","page_token":"page2"})
    );
    assert!(!calls.iter().any(|r| r.url.contains(LEGACY)));
}

#[test]
fn unavailable_or_malformed_host_reads_preserve_the_route_and_fail_explicitly() {
    let core = connected(RouteTransport::local());
    core.transport()
        .enqueue("GET", "/v1/info", vec![Reply::json(200, ENABLED)]);
    block_on(core.panel_features()).unwrap();
    core.transport().enqueue(
        "POST",
        &format!("{PREFIX}GetCapabilities"),
        vec![
            Reply::json(200, json!({"capabilities":READS}).to_string()),
            Reply::json(503, r#"{"code":"unavailable"}"#),
        ],
    );
    assert_eq!(
        block_on(core.pull_request_host_methods("conv_a"))
            .unwrap()
            .len(),
        6
    );
    assert!(matches!(
        block_on(core.pull_request_host_methods("conv_a")),
        Err(SessionError::HostOffline { .. })
    ));
    core.transport().enqueue(
        "POST",
        &format!("{PREFIX}GetPullRequestDiff"),
        vec![
            Reply::json(200, r#"{"payload":null}"#),
            Reply::json(200, r#"{"payload":{"patch":"ok"}}"#),
        ],
    );
    let diff = || {
        block_on(core.host_resource_read_at(
            &format!("{LEGACY}/diff"),
            &["src", "lib.rs"],
            &[("previous_path", "old.rs".to_owned())],
        ))
    };
    assert!(matches!(
        diff(),
        Err(SessionError::MalformedResponse { .. })
    ));
    assert_eq!(diff().unwrap(), json!({"patch":"ok"}));
    assert_eq!(
        body_json(core.transport().taken().last().unwrap()),
        json!({"path":"src/lib.rs","previous_path":"old.rs"})
    );
}
