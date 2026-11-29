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

const ATTACHMENT: &str =
    "https://github.com/user-attachments/assets/12345678-aaaa-bbbb-cccc-123456789abc";

fn image_stream(mime: &str, end: &serde_json::Value) -> Reply {
    use super::workspace_comparison_tests::frame;
    Reply::Typed {
        status: 200,
        content_type: "application/connect+json".to_owned(),
        body: [
            frame(
                0,
                &json!({"metadata":{"contentType":mime,"size":"3"},"data":"AQI="}),
            ),
            frame(0, &json!({"data":"Aw=="})),
            frame(2, end),
        ]
        .concat(),
    }
}

#[test]
fn authorized_pr_images_use_the_linked_pr_and_only_the_sessions_stream() {
    let core = connected(RouteTransport::local());
    let pr = "https://github.com/o/r/pull/7/files?view=unified#discussion";
    let method = "ReadPullRequestImage";
    let route = format!("{PREFIX}{method}");
    core.transport()
        .enqueue("GET", "/v1/info", vec![Reply::json(200, ENABLED)]);
    block_on(core.panel_features()).unwrap();
    let mut grants = READS.to_vec();
    grants.push(method);
    let granted = Reply::json(200, json!({"capabilities":grants}).to_string());
    core.transport().enqueue(
        "POST",
        &format!("{PREFIX}GetCapabilities"),
        vec![
            Reply::json(200, json!({"capabilities":READS}).to_string()),
            granted,
        ],
    );
    assert!(matches!(
        block_on(core.read_pull_request_image("conv_a", pr, ATTACHMENT)),
        Err(SessionError::Rejected { status: 501, .. })
    ));
    assert!(
        !core
            .transport()
            .taken()
            .iter()
            .any(|r| r.url.ends_with(method))
    );
    block_on(core.pull_request_host_methods("conv_a")).unwrap();
    core.transport().enqueue(
        "POST",
        &route,
        vec![
            image_stream("image/png", &json!({})),
            image_stream("image/svg+xml", &json!({})),
            image_stream("image/gif", &json!({"error":{"code":"permission_denied"}})),
            Reply::json(403, "{}"),
            Reply::json(302, ""),
        ],
    );
    assert_eq!(
        block_on(core.read_pull_request_image("conv_a", pr, &ATTACHMENT.to_uppercase())).unwrap(),
        [1, 2, 3]
    );
    for _ in 0..4 {
        assert!(block_on(core.read_pull_request_image("conv_a", pr, ATTACHMENT)).is_err());
    }
    let requests = core.transport().taken();
    let calls: Vec<_> = requests
        .iter()
        .filter(|call| call.url.ends_with(method))
        .collect();
    assert_eq!(calls.len(), 5);
    for call in calls {
        assert!(call.url.ends_with(&route));
        assert!(
            call.headers
                .contains(&HttpHeader::new("Content-Type", "application/connect+json"))
        );
        let body = call.body.as_deref().unwrap();
        assert_eq!(body[0], 0);
        assert_eq!(
            serde_json::from_slice::<serde_json::Value>(&body[5..]).unwrap(),
            json!({"pr_url":"https://github.com/o/r/pull/7","image_url":ATTACHMENT})
        );
    }
    assert!(
        requests
            .iter()
            .all(|call| !call.url.starts_with("https://github.com"))
    );
}

#[test]
fn unsupported_pr_and_image_targets_never_send_a_request() {
    let core = connected(RouteTransport::local());
    let initial = core.transport().taken().len();
    let pr = "https://github.com/o/r/pull/7";
    for address in [
        ATTACHMENT.replace("github.com", "example.com"),
        format!("{ATTACHMENT}?variant=small"),
        format!("{ATTACHMENT}/preview"),
        ATTACHMENT.replace("user-attachments/", "other/"),
    ] {
        assert!(block_on(core.read_pull_request_image("conv_a", pr, &address)).is_err());
    }
    for invalid in [
        URL,
        "https://github.com/o/r/issues/7",
        "https://github.com/o/r/pull/0",
    ] {
        assert!(block_on(core.read_pull_request_image("conv_a", invalid, ATTACHMENT)).is_err());
    }
    assert_eq!(core.transport().taken().len(), initial);
}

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

#[test]
fn host_merge_keeps_the_confirmed_head_and_account_and_does_not_replay() {
    use super::pull_request_edits::MergeMethod;
    let core = connected(RouteTransport::local());
    core.transport()
        .enqueue("GET", "/v1/info", vec![Reply::json(200, ENABLED)]);
    block_on(core.panel_features()).unwrap();
    let mut served = READS.to_vec();
    served.push("MergePullRequestAsAccount");
    core.transport().enqueue(
        "POST",
        &format!("{PREFIX}GetCapabilities"),
        vec![Reply::json(200, json!({"capabilities":served}).to_string())],
    );
    let merge_method = format!("{PREFIX}MergePullRequestAsAccount");
    core.transport().enqueue(
        "POST",
        &merge_method,
        vec![
            Reply::json(200, r#"{"payload":{}}"#),
            Reply::json(200, json!({"payload":{"pr_url":URL}}).to_string()),
        ],
    );
    let merge = || {
        block_on(core.merge_pull_request_as(
            "conv_a",
            URL,
            MergeMethod::Squash,
            "head-a",
            Some("reviewer"),
        ))
    };
    assert!(matches!(
        merge(),
        Err(SessionError::DeliveryUncertain { .. })
    ));
    let ambiguous = core.transport().taken();
    let writes = ambiguous
        .iter()
        .filter(|r| r.url.contains(&merge_method))
        .collect::<Vec<_>>();
    assert_eq!(writes.len(), 1);
    assert_eq!(
        body_json(writes[0]),
        json!({"pr_url":URL,"merge_method":"squash","expected_head_oid":"head-a","account":"reviewer"})
    );
    assert_eq!(merge(), Ok(()));
    assert!(matches!(
        block_on(core.merge_pull_request("conv_a", URL, MergeMethod::Squash, "head-a")),
        Err(SessionError::Rejected { status: 501, .. })
    ));
    assert!(
        !core
            .transport()
            .taken()
            .iter()
            .any(|r| r.url.contains(LEGACY))
    );
}

#[test]
fn host_comment_edits_require_a_recognized_answer_and_never_switch_to_classic() {
    let core = connected(RouteTransport::local());
    core.transport()
        .enqueue("GET", "/v1/info", vec![Reply::json(200, ENABLED)]);
    block_on(core.panel_features()).unwrap();
    let mut methods = READS.to_vec();
    methods.push("ReplyToReviewThread");
    core.transport().enqueue(
        "POST",
        &format!("{PREFIX}GetCapabilities"),
        vec![Reply::json(
            200,
            json!({"capabilities":methods}).to_string(),
        )],
    );
    let send = format!("{PREFIX}ReplyToReviewThread");
    core.transport().enqueue(
        "POST",
        &send,
        vec![
            Reply::json(500, r#"{"code":"internal"}"#),
            Reply::json(200, r#"{"payload":{"comment":null}}"#),
        ],
    );
    let comment =
        || block_on(core.reply_to_review_thread("conv_a", URL, "thread-a", "Looks good."));
    for _ in 0..2 {
        assert!(matches!(
            comment(),
            Err(SessionError::DeliveryUncertain { .. })
        ));
    }
    let calls = core.transport().taken();
    let sends: Vec<_> = calls.iter().filter(|r| r.url.contains(&send)).collect();
    assert_eq!(sends.len(), 2);
    assert_eq!(
        body_json(sends[0]),
        json!({"pr_url":URL,"thread_id":"thread-a","body":"Looks good."})
    );
    assert!(!calls.iter().any(|r| r.url.contains(LEGACY)));
}

#[test]
fn host_pending_review_reads_validate_private_draft_counts_and_missing_grants() {
    let core = connected(RouteTransport::local());
    core.transport()
        .enqueue("GET", "/v1/info", vec![Reply::json(200, ENABLED)]);
    block_on(core.panel_features()).unwrap();
    let mut methods = READS.to_vec();
    methods.push("GetPendingReview");
    core.transport().enqueue(
        "POST",
        &format!("{PREFIX}GetCapabilities"),
        vec![Reply::json(
            200,
            json!({"capabilities":methods}).to_string(),
        )],
    );
    let draft = json!({"id":"draft-a","body":"Earlier draft","can_update":true,"can_delete":true});
    let mut page = json!({"object":"session.github.pr_pending_review","head_sha":"head-a","review":{"id":"review-a","body":"","commit_oid":"head-a","read_count":1,"comment_count":2},"threads":[{"path":"notes.md","line":3,"comments":{"data":[draft]}}],"unplaced":[],"complete":false});
    let partial = json!({"payload":page});
    page["complete"] = true.into();
    let bad_count = json!({"payload":page});
    page["review"]["read_count"] = 2.into();
    page["unplaced"] = json!([draft]);
    core.transport().enqueue(
        "POST",
        &format!("{PREFIX}GetPendingReview"),
        vec![partial, bad_count, json!({"payload":page})]
            .into_iter()
            .map(|v| Reply::json(200, v.to_string()))
            .collect(),
    );
    let read = || block_on(core.pending_pull_request_review("conv_a", URL));
    let received = read().unwrap();
    assert!(!received.complete);
    assert_eq!(received.review.unwrap().comment_count, 2);
    assert_eq!(received.drafts[0].path.as_deref(), Some("notes.md"));
    for _ in 0..2 {
        assert!(matches!(
            read(),
            Err(SessionError::MalformedResponse { .. })
        ));
    }
    let start = super::pending_pull_request_review::Change::Start {
        commit: "head-a".into(),
    };
    assert!(matches!(
        block_on(core.change_pending_pull_request_review("conv_a", URL, &start)),
        Err(SessionError::Rejected { status: 501, .. })
    ));
    assert!(
        !core
            .transport()
            .taken()
            .iter()
            .any(|r| r.url.contains(LEGACY) || r.url.ends_with("StartPendingReview"))
    );
}

#[test]
fn host_pending_review_writes_pin_the_review_and_validate_the_provider_receipt() {
    let core = connected(RouteTransport::local());
    core.transport()
        .enqueue("GET", "/v1/info", vec![Reply::json(200, ENABLED)]);
    block_on(core.panel_features()).unwrap();
    let mut methods = READS.to_vec();
    methods.extend([
        "AddPendingReviewComment",
        "UpdatePendingReviewComment",
        "SubmitPendingReview",
    ]);
    core.transport().enqueue(
        "POST",
        &format!("{PREFIX}GetCapabilities"),
        vec![Reply::json(
            200,
            json!({"capabilities":methods}).to_string(),
        )],
    );
    for (method, change, receipt, request) in pending_review_write_cases() {
        let target = format!("{PREFIX}{method}");
        let mut wrong = receipt.clone();
        match method {
            "UpdatePendingReviewComment" => wrong["comment_id"] = "another".into(),
            "AddPendingReviewComment" => wrong["thread_id"] = "another".into(),
            _ => wrong["review"]["state"] = "PENDING".into(),
        }
        core.transport().enqueue(
            "POST",
            &target,
            [wrong, receipt]
                .into_iter()
                .map(|v| Reply::json(200, json!({"payload":v}).to_string()))
                .collect(),
        );
        let change_review =
            || block_on(core.change_pending_pull_request_review("conv_a", URL, &change));
        assert!(matches!(
            change_review(),
            Err(SessionError::DeliveryUncertain { .. })
        ));
        assert!(change_review().is_ok());
        let calls = core.transport().taken();
        let sends = calls
            .iter()
            .filter(|r| r.url.ends_with(method))
            .collect::<Vec<_>>();
        assert_eq!(sends.len(), 2);
        assert_eq!(body_json(sends[0]), request);
        assert!(!calls.iter().any(|r| r.url.contains(LEGACY)));
    }
}

fn pending_review_write_cases() -> [(
    &'static str,
    super::pending_pull_request_review::Change,
    serde_json::Value,
    serde_json::Value,
); 3] {
    use super::pending_pull_request_review::{Change, Event};
    [
        (
            "UpdatePendingReviewComment",
            Change::Edit {
                review: "review-a".into(),
                comment: "draft-a".into(),
                digest: "original-digest".into(),
                body: "Revised".into(),
            },
            json!({"pr_url":URL,"comment_id":"draft-a","body":"Revised"}),
            json!({"pr_url":URL,"pending_review_id":"review-a","comment_node_id":"draft-a","expected_body_sha256":"original-digest","body":"Revised"}),
        ),
        (
            "AddPendingReviewComment",
            Change::Reply {
                review: "review-a".into(),
                head: "head-a".into(),
                thread: "thread-a".into(),
                body: "Reply".into(),
            },
            json!({"pr_url":URL,"review_id":"review-a","thread_id":"thread-a","comment":{"id":"new","body":"Reply"}}),
            json!({"pr_url":URL,"pending_review_id":"review-a","expected_head_oid":"head-a","in_reply_to_thread_id":"thread-a","body":"Reply"}),
        ),
        (
            "SubmitPendingReview",
            Change::Submit {
                review: "review-a".into(),
                commit: "head-a".into(),
                event: Event::RequestChanges,
                body: "Please revise".into(),
            },
            json!({"pr_url":URL,"event":"REQUEST_CHANGES","state":"CHANGES_REQUESTED","review":{"id":"review-a","state":"CHANGES_REQUESTED","commit_oid":"head-a"}}),
            json!({"pr_url":URL,"pending_review_id":"review-a","commit_oid":"head-a","event":"REQUEST_CHANGES","body":"Please revise"}),
        ),
    ]
}

#[test]
fn host_pull_request_lifecycle_only_accepts_receipts_for_its_target_and_requested_state() {
    use super::pull_request_lifecycle::Change;
    let core = connected(RouteTransport::local());
    core.transport()
        .enqueue("GET", "/v1/info", vec![Reply::json(200, ENABLED)]);
    block_on(core.panel_features()).unwrap();
    let mut methods = READS.to_vec();
    methods.extend(["SetPullRequestState", "SetPullRequestDraft"]);
    core.transport().enqueue(
        "POST",
        &format!("{PREFIX}GetCapabilities"),
        vec![Reply::json(
            200,
            json!({"capabilities":methods}).to_string(),
        )],
    );
    for (change, method, name, value, answer) in [
        (
            Change::Close,
            "SetPullRequestState",
            "state",
            json!("closed"),
            json!({"object":"session.github.pr_state","pr_url":URL,"state":"CLOSED"}),
        ),
        (
            Change::Reopen,
            "SetPullRequestState",
            "state",
            json!("open"),
            json!({"object":"session.github.pr_state","pr_url":URL,"state":"OPEN"}),
        ),
        (
            Change::MarkReady,
            "SetPullRequestDraft",
            "draft",
            json!(false),
            json!({"object":"session.github.pr_draft","pr_url":URL,"is_draft":false}),
        ),
        (
            Change::MakeDraft,
            "SetPullRequestDraft",
            "draft",
            json!(true),
            json!({"object":"session.github.pr_draft","pr_url":URL,"is_draft":true}),
        ),
    ] {
        let path = format!("{PREFIX}{method}");
        let mut wrong = answer.clone();
        wrong["pr_url"] = "https://example.org/o/r/pull/9".into();
        core.transport().enqueue(
            "POST",
            &path,
            [wrong, answer]
                .into_iter()
                .map(|a| Reply::json(200, json!({"payload":a}).to_string()))
                .collect(),
        );
        let send = || block_on(core.change_pull_request_lifecycle("conv_a", URL, change));
        assert!(matches!(
            send(),
            Err(SessionError::DeliveryUncertain { .. })
        ));
        assert!(send().is_ok());
        assert_eq!(
            body_json(core.transport().taken().last().unwrap()),
            json!({"pr_url":URL,name:value})
        );
    }
    let calls = core.transport().taken();
    assert!(!calls.iter().any(|r| r.url.contains(LEGACY)));
    for method in ["SetPullRequestState", "SetPullRequestDraft"] {
        assert_eq!(
            calls
                .iter()
                .filter(|request| request.url.ends_with(method))
                .count(),
            4
        );
    }
}

#[test]
fn merge_queue_reads_and_changes_bind_receipts_to_membership_pr_and_head() {
    let core = connected(RouteTransport::local());
    core.transport()
        .enqueue("GET", "/v1/info", vec![Reply::json(200, ENABLED)]);
    block_on(core.panel_features()).unwrap();
    let mut methods = READS.to_vec();
    methods.extend(["GetMergeQueue", "EnqueuePullRequest", "DequeuePullRequest"]);
    core.transport().enqueue(
        "POST",
        &format!("{PREFIX}GetCapabilities"),
        vec![Reply::json(
            200,
            json!({"capabilities":methods}).to_string(),
        )],
    );
    let answer = |queued: bool, head: &str| json!({"object":"session.github.merge_queue","pr_url":URL,"enabled":true,"queued":queued,"head_sha":head,"position":3,"state":"QUEUED"});
    for (method, head, queued) in [
        ("EnqueuePullRequest", Some("head-a"), true),
        ("DequeuePullRequest", None, false),
    ] {
        let wanted = answer(queued, "head-a");
        let mut wrong = wanted.clone();
        wrong["pr_url"] = "https://example.org/o/r/pull/8".into();
        let mut attempts = vec![wrong, answer(!queued, "head-a")];
        if queued {
            attempts.push(answer(true, "head-b"));
        }
        let rejected = attempts.len();
        attempts.push(wanted);
        core.transport().enqueue(
            "POST",
            &format!("{PREFIX}{method}"),
            attempts
                .into_iter()
                .map(|a| Reply::json(200, json!({"payload":a}).to_string()))
                .collect(),
        );
        for _ in 0..rejected {
            assert!(matches!(
                block_on(core.change_pull_request_queue("conv_a", URL, head)),
                Err(SessionError::DeliveryUncertain { .. })
            ));
        }
        let receipt = block_on(core.change_pull_request_queue("conv_a", URL, head)).unwrap();
        assert_eq!(receipt.queued, Some(queued));
        assert_eq!(receipt.position, queued.then_some(3));
        let request = body_json(core.transport().taken().last().unwrap());
        assert_eq!(
            request,
            if queued {
                json!({"pr_url":URL,"expected_head_oid":"head-a"})
            } else {
                json!({"pr_url":URL})
            }
        );
    }
    core.transport().enqueue("POST", &format!("{PREFIX}GetMergeQueue"),vec![
        Reply::json(200,json!({"payload":answer(false,"head-a")}).to_string()),
        Reply::json(200,json!({"payload":{"object":"session.github.merge_queue","pr_url":URL,"queued":"true"}}).to_string())
    ]);
    assert_eq!(
        block_on(core.pull_request_merge_queue("conv_a", URL))
            .unwrap()
            .state,
        None
    );
    assert!(matches!(
        block_on(core.pull_request_merge_queue("conv_a", URL)),
        Err(SessionError::MalformedResponse { .. })
    ));
    assert!(
        !core
            .transport()
            .taken()
            .iter()
            .any(|r| r.url.contains(LEGACY))
    );
}

fn publication_receipts() -> [(
    &'static str,
    super::pull_request_publication::Change<'static>,
    serde_json::Value,
); 8] {
    use super::pending_pull_request_review::Event;
    use super::pull_request_edits::MergeMethod;
    use super::pull_request_publication::Change;
    [
        (
            "EnableAutoMerge",
            Change::AutoMerge(MergeMethod::Squash, "abc"),
            json!({"object":"session.github.pr_auto_merge_batch","results":[{"pr_url":URL,"enabled_at":"now"}]}),
        ),
        (
            "SetReviewThreadResolved",
            Change::Resolution("thread-a", true),
            json!({"object":"session.github.review_thread_resolution","pr_url":URL,"thread_id":"thread-a","resolved":true}),
        ),
        (
            "EditComment",
            Change::Edit {
                inline: false,
                number: 7,
                original: "before",
                body: "after",
            },
            json!({"object":"session.github.comment_edit","pr_url":URL,"comment_id":7,"body":"after"}),
        ),
        (
            "DeleteComment",
            Change::Delete(true, 7),
            json!({"object":"session.github.comment_deleted","pr_url":URL,"comment_id":7}),
        ),
        (
            "AddReaction",
            Change::React(false, 7, "HEART", true),
            json!({"object":"session.github.reaction","pr_url":URL,"comment_id":7,"content":"HEART","reacted":true}),
        ),
        (
            "RemoveReaction",
            Change::React(true, 7, "HEART", false),
            json!({"object":"session.github.reaction","pr_url":URL,"comment_id":7,"content":"HEART","reacted":false}),
        ),
        (
            "SubmitReview",
            Change::Review(Event::Comment, "abc", "Notes"),
            json!({"object":"session.github.pr_review","pr_url":URL,"review":{"id":"r1","state":"COMMENTED","body":"Notes","commit_oid":"abc"}}),
        ),
        (
            "SubmitReviewVerdict",
            Change::Review(Event::Approve, "abc", ""),
            json!({"object":"session.github.pr_review","pr_url":URL,"review":{"id":"r2","state":"APPROVED","body":"","commit_oid":"abc"}}),
        ),
    ]
}

fn host_with_additional_pr_methods(
    extra: impl IntoIterator<Item = &'static str>,
) -> super::ClientCore<RouteTransport> {
    let core = connected(RouteTransport::local());
    core.transport()
        .enqueue("GET", "/v1/info", vec![Reply::json(200, ENABLED)]);
    block_on(core.panel_features()).unwrap();
    let mut methods = READS.to_vec();
    methods.extend(extra);
    core.transport().enqueue(
        "POST",
        &format!("{PREFIX}GetCapabilities"),
        vec![Reply::json(
            200,
            json!({"capabilities":methods}).to_string(),
        )],
    );
    core
}

#[test]
fn published_actions_only_accept_the_exact_provider_receipt() {
    use super::pull_request_edits::MergeMethod;
    use super::pull_request_publication::Change;
    let cases = publication_receipts();
    let core = host_with_additional_pr_methods(cases.iter().map(|(method, _, _)| *method));
    for (method, change, answer) in cases {
        let path = format!("{PREFIX}{method}");
        let mut wrong = answer.clone();
        if method == "EnableAutoMerge" {
            wrong["results"][0]["pr_url"] = "other".into();
        } else {
            wrong["pr_url"] = "other".into();
        }
        core.transport().enqueue(
            "POST",
            &path,
            [wrong, answer]
                .into_iter()
                .map(|p| Reply::json(200, json!({"payload":p}).to_string()))
                .collect(),
        );
        let mismatched = block_on(core.publish_pull_request_change("conv_a", URL, change));
        assert!(
            matches!(mismatched, Err(SessionError::DeliveryUncertain { .. })),
            "{method}: {mismatched:?}"
        );
        block_on(core.publish_pull_request_change("conv_a", URL, change)).unwrap();
        let sent = body_json(core.transport().taken().last().unwrap());
        match method {
            "EditComment" => {
                assert_eq!(sent["kind"], "issue");
                assert_eq!(sent["comment_id"], "7");
                assert_eq!(sent["expected_body_sha256"].as_str().unwrap().len(), 64);
            }
            "EnableAutoMerge" => assert_eq!(
                sent["pull_requests"][0],
                json!({"pr_url":URL,"merge_method":"squash","expected_head_oid":"abc"})
            ),
            "DeleteComment" => assert_eq!(sent["kind"], "review"),
            "SubmitReviewVerdict" => assert_eq!(sent["event"], "APPROVE"),
            _ => {}
        }
    }
    let path = format!("{PREFIX}EnableAutoMerge");
    for (uncertain, expected) in [(false, false), (true, true)] {
        let answer = json!({"payload":{"object":"session.github.pr_auto_merge_batch","results":[{"pr_url":URL,"error":"Refused","unconfirmed":uncertain}]}});
        core.transport()
            .enqueue("POST", &path, vec![Reply::json(200, answer.to_string())]);
        let error = block_on(core.publish_pull_request_change(
            "conv_a",
            URL,
            Change::AutoMerge(MergeMethod::Merge, "abc"),
        ))
        .unwrap_err();
        assert_eq!(
            matches!(error, SessionError::DeliveryUncertain { .. }),
            expected
        );
        assert!(matches!(
            error,
            SessionError::DeliveryUncertain { .. } | SessionError::Rejected { status: 422, .. }
        ));
    }
}

#[test]
fn comment_rights_require_exact_provider_ids_and_authorization() {
    use super::pull_request_detail::decode_comment;
    let mut item = json!({"database_id":7,"viewer_did_author":false,"can_delete":true,"can_update":true,"can_react":true,"reactions":[{"content":"HEART","count":2,"viewer_reacted":true}]});
    let rights = |value: &serde_json::Value| {
        decode_comment(value.as_object().unwrap())
            .unwrap()
            .publication
    };
    let first = rights(&item).unwrap();
    assert!(!first.can_delete && !first.can_edit && first.can_react);
    item["viewer_did_author"] = true.into();
    item["reactions"][0]
        .as_object_mut()
        .unwrap()
        .remove("viewer_reacted");
    let partial = rights(&item).unwrap();
    assert!(partial.can_delete && partial.can_edit && !partial.can_react);
    assert_eq!(partial.reactions[0].count, 2);
    item["database_id"] = json!(1_u64 << 53);
    assert!(rights(&item).is_none());
}

fn answer_pr_read(
    core: &super::ClientCore<RouteTransport>,
    method: &str,
    value: &serde_json::Value,
) {
    core.transport().enqueue(
        "POST",
        &format!("{PREFIX}{method}"),
        vec![Reply::json(200, json!({"payload":value}).to_string())],
    );
}

#[test]
fn discovered_branch_references_and_stats_bind_to_the_host_request() {
    let core = host_with_additional_pr_methods([
        "ListBranchPullRequests",
        "LookupPullRequest",
        "GetPullRequestListStats",
    ]);
    let row = json!({"url":URL,"number":7,"state":"OPEN","title":"Matching","is_draft":true});
    answer_pr_read(
        &core,
        "ListBranchPullRequests",
        &json!({"object":"list","data":[row,{"url":"https://example.org/r/7","number":7}],"has_more":false}),
    );
    let found = block_on(core.branch_pull_requests("conv_a", "topic")).unwrap();
    assert!(found.has_more);
    assert_eq!(found.items.len(), 1);
    assert_eq!(
        found.items[0].status,
        super::pull_requests::PullRequestStatus::Draft
    );
    assert_eq!(
        body_json(core.transport().taken().last().unwrap()),
        json!({"branch":"topic"})
    );
    let mut lookup = row;
    lookup["object"] = "session.github.pull_request_lookup".into();
    answer_pr_read(&core, "LookupPullRequest", &lookup);
    assert_eq!(
        block_on(core.lookup_pull_request("conv_a", URL))
            .unwrap()
            .number,
        7
    );
    lookup["url"] = "https://example.org/o/r/pull/8".into();
    answer_pr_read(&core, "LookupPullRequest", &lookup);
    assert!(block_on(core.lookup_pull_request("conv_a", URL)).is_err());
    for rogue in [false, true] {
        let url = if rogue {
            "https://example.org/o/r/pull/8"
        } else {
            URL
        };
        answer_pr_read(
            &core,
            "GetPullRequestListStats",
            &json!({"object":"list","data":[{"url":url,"additions":12,"deletions":3}]}),
        );
        let stats = block_on(core.pull_request_list_stats("conv_a", &[URL.to_owned()]));
        if rogue {
            assert!(stats.is_err());
        } else {
            assert_eq!(stats.unwrap()[0].additions, Some(12));
        }
    }
    assert!(
        block_on(core.pull_request_list_stats(
            "conv_a",
            &[URL.to_owned(), "https://example.com/a/b/pull/2".into()]
        ))
        .is_err()
    );
    assert!(
        !core
            .transport()
            .taken()
            .iter()
            .any(|r| r.url.contains(LEGACY))
    );
}

#[test]
fn reviewer_search_uses_the_host_list_envelope_and_scope() {
    let core = host_with_additional_pr_methods(["SearchReviewers"]);
    answer_pr_read(
        &core,
        "SearchReviewers",
        &json!({"object":"list","data":[{"login":"team-a","kind":"team","name":"Team A"}],"has_more":true}),
    );
    let candidates = block_on(core.search_pull_request_reviewers("conv_a", URL, "team")).unwrap();
    assert_eq!(candidates.items[0].login, "team-a");
    assert!(candidates.has_more);
    assert_eq!(
        body_json(core.transport().taken().last().unwrap()),
        json!({"pr_url":URL,"text":"team","page_size":20})
    );
}

#[test]
fn hosted_attachment_and_markdown_completion_use_the_gated_provider() {
    let core = connected(RouteTransport::local());
    core.transport()
        .enqueue("GET", "/v1/info", vec![Reply::json(200, ENABLED)]);
    block_on(core.panel_features()).unwrap();
    let mut methods = READS.to_vec();
    methods.extend(["UploadAttachment", "SearchCompletions"]);
    core.transport().enqueue(
        "POST",
        &format!("{PREFIX}GetCapabilities"),
        vec![Reply::json(
            200,
            json!({"capabilities":methods}).to_string(),
        )],
    );
    let complete = format!("{PREFIX}SearchCompletions");
    core.transport().enqueue("POST",&complete,vec![
      Reply::json(200,json!({"payload":{"kind":"reference","pull_requests":[{"url":URL,"number":7,"title":"Notes","state":"OPEN"},{"url":"https://example.org/other/repo/pull/3","number":3,"state":"OPEN"}]}}).to_string()),
      Reply::json(200,json!({"payload":{"kind":"mention","people":[{"login":"reader","name":"Reader"},{"login":"bad name"}]}}).to_string())
    ]);
    let refs = block_on(core.pull_request_completions("conv_a", URL, true, "Notes")).unwrap();
    assert_eq!(refs.len(), 1);
    assert_eq!(refs[0].insert, "#7");
    let people = block_on(core.pull_request_completions("conv_a", URL, false, "read")).unwrap();
    assert_eq!(people.len(), 1);
    assert_eq!(people[0].insert, "@reader");
    let path = format!("{PREFIX}UploadAttachment");
    let receipt = |url: &str| {
        Reply::json(200,json!({"payload":{"object":"session.github.pr_attachment","url":url,"name":"picture.png","content_type":"image/png"}}).to_string())
    };
    core.transport().enqueue(
        "POST",
        &path,
        vec![
            receipt("https://example.com/user-attachments/assets/a1"),
            receipt("https://example.org/user-attachments/assets/ac-dc"),
        ],
    );
    let send = || {
        block_on(core.upload_pull_request_attachment(
            "conv_a",
            URL,
            "picture.png",
            "image/png",
            b"abc",
            "boundary",
        ))
    };
    assert!(matches!(
        send(),
        Err(SessionError::DeliveryUncertain { .. })
    ));
    assert_eq!(
        send().unwrap().url,
        "https://example.org/user-attachments/assets/ac-dc"
    );
    assert_eq!(
        body_json(core.transport().taken().last().unwrap()),
        json!({"pr_url":URL,"name":"picture.png","content":"YWJj"})
    );
    assert!(
        !core
            .transport()
            .taken()
            .iter()
            .any(|r| r.url.contains(LEGACY))
    );
}

#[test]
fn stack_range_requires_a_patch_for_the_same_child_revision() {
    let core = connected(RouteTransport::local());
    core.transport()
        .enqueue("GET", "/v1/info", vec![Reply::json(200, ENABLED)]);
    block_on(core.panel_features()).unwrap();
    let methods: Vec<_> = READS
        .into_iter()
        .chain(["ComparePullRequestRange"])
        .collect();
    core.transport().enqueue(
        "POST",
        &format!("{PREFIX}GetCapabilities"),
        vec![Reply::json(
            200,
            json!({"capabilities":methods}).to_string(),
        )],
    );
    let method = format!("{PREFIX}ComparePullRequestRange");
    let head = "a".repeat(40);
    let base = "b".repeat(40);
    let replies = [
        json!({}),
        json!({"patch":"","head_sha":base}),
        json!({"patch":"","pr_url":"https://example.org/o/r/pull/9"}),
        json!({"patch":"","head_sha":head,"pr_url":URL}),
    ];
    core.transport().enqueue(
        "POST",
        &method,
        replies
            .into_iter()
            .map(|payload| Reply::json(200, json!({"payload":payload}).to_string()))
            .collect(),
    );
    let compare = || block_on(core.pull_request_compare_diff("conv_a", URL, &base, &head));
    for _ in 0..3 {
        assert!(matches!(
            compare(),
            Err(SessionError::MalformedResponse { .. })
        ));
    }
    assert_eq!(compare().unwrap().patch, "");
}
