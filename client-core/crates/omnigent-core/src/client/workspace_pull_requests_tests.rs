//! The session's feature- and capability-gated pull request route.

use futures::executor::block_on;
use serde_json::{Value, json};

use super::pending_pull_request_review::{Change as PendingChange, Event};
use super::pull_request_detail::decode_comment;
use super::pull_request_edits::MergeMethod;
use super::pull_request_lifecycle::Change as LifecycleChange;
use super::pull_request_publication::Change as PubChange;
use super::pull_requests::PullRequestStatus;
use super::test_support::{Reply, RouteTransport, body_json, connected};
use super::workspace_comparison_tests::frame;
use super::{ClientCore, SessionError};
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

fn host_pr_core(extra: &[&str]) -> ClientCore<RouteTransport> {
    let core = connected(RouteTransport::local());
    core.transport()
        .enqueue("GET", "/v1/info", vec![Reply::json(200, ENABLED)]);
    block_on(core.panel_features()).unwrap();
    let methods: Vec<&str> = READS.into_iter().chain(extra.iter().copied()).collect();
    core.transport().enqueue(
        "POST",
        &format!("{PREFIX}GetCapabilities"),
        vec![Reply::json(
            200,
            json!({"capabilities": methods}).to_string(),
        )],
    );
    core
}

fn enqueue_payloads(core: &ClientCore<RouteTransport>, method: &str, payloads: &[Value]) {
    core.transport().enqueue(
        "POST",
        &format!("{PREFIX}{method}"),
        payloads
            .iter()
            .map(|p| Reply::json(200, json!({"payload": p}).to_string()))
            .collect(),
    );
}

fn image_stream(mime: &str, end: &Value) -> Reply {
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
fn pr_image_streaming_enforces_grants_mime_and_target_validation() {
    let core = connected(RouteTransport::local());
    let initial = core.transport().taken().len();
    let pr = "https://github.com/o/r/pull/7/files?view=unified#discussion";
    for bad in [
        ATTACHMENT.replace("github.com", "example.com"),
        format!("{ATTACHMENT}?variant=small"),
        ATTACHMENT.replace("user-attachments/", "other/"),
    ] {
        assert!(
            block_on(core.read_pull_request_image("conv_a", "https://github.com/o/r/pull/7", &bad))
                .is_err()
        );
    }
    for bad_pr in [
        URL,
        "https://github.com/o/r/issues/7",
        "https://github.com/o/r/pull/0",
    ] {
        assert!(block_on(core.read_pull_request_image("conv_a", bad_pr, ATTACHMENT)).is_err());
    }
    assert_eq!(core.transport().taken().len(), initial);

    let method = "ReadPullRequestImage";
    let route = format!("{PREFIX}{method}");
    core.transport()
        .enqueue("GET", "/v1/info", vec![Reply::json(200, ENABLED)]);
    block_on(core.panel_features()).unwrap();
    let mut grants = READS.to_vec();
    grants.push(method);
    core.transport().enqueue(
        "POST",
        &format!("{PREFIX}GetCapabilities"),
        vec![
            Reply::json(200, json!({"capabilities": READS}).to_string()),
            Reply::json(200, json!({"capabilities": grants}).to_string()),
        ],
    );
    assert!(matches!(
        block_on(core.read_pull_request_image("conv_a", pr, ATTACHMENT)),
        Err(SessionError::Rejected { status: 501, .. })
    ));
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
    let calls: Vec<_> = core
        .transport()
        .taken()
        .into_iter()
        .filter(|r| r.url.ends_with(method))
        .collect();
    assert_eq!(calls.len(), 5);
    let body = calls[0].body.as_deref().unwrap();
    assert_eq!(body[0], 0);
    assert_eq!(
        serde_json::from_slice::<Value>(&body[5..]).unwrap(),
        json!({"pr_url": "https://github.com/o/r/pull/7", "image_url": ATTACHMENT})
    );
    assert!(
        core.transport()
            .taken()
            .iter()
            .all(|c| !c.url.starts_with("https://github.com"))
    );
}

#[test]
#[allow(clippy::too_many_lines, reason = "consolidated scenario test")]
fn host_pr_gating_connect_routing_errors_and_stack_range() {
    let core = connected(RouteTransport::local());
    let grants = format!("{PREFIX}GetCapabilities");
    for missing in [
        "pull_requests_v2",
        "workspace_sidebar_v2",
        "workspace_api_server_access",
    ] {
        let mut info: Value = serde_json::from_str(ENABLED).unwrap();
        info["features"][missing] = false.into();
        core.transport()
            .enqueue("GET", "/v1/info", vec![Reply::json(200, info.to_string())]);
        assert!(!block_on(core.panel_features()).unwrap().host_pull_requests);
        assert_eq!(
            block_on(core.pull_request_host_methods("conv_a")).unwrap(),
            Vec::<String>::new()
        );
    }
    // Missing required page read falls back to legacy; 503 surfaces HostOffline.
    core.transport()
        .enqueue("GET", "/v1/info", vec![Reply::json(200, ENABLED)]);
    assert!(block_on(core.panel_features()).unwrap().host_pull_requests);
    core.transport().enqueue(
        "POST",
        &grants,
        vec![
            Reply::json(200, json!({"capabilities": &READS[1..]}).to_string()),
            Reply::json(503, r#"{"code":"unavailable"}"#),
        ],
    );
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
    assert!(matches!(
        block_on(core.pull_request_host_methods("conv_a")),
        Err(SessionError::HostOffline { .. })
    ));

    // Enabled host route uses Connect headers, rejects ungranted routes with 501, and checks diff/range payloads.
    let core = host_pr_core(&["ComparePullRequestRange"]);
    enqueue_payloads(&core, "GetPullRequest", &[json!({"available": false})]);
    enqueue_payloads(
        &core,
        "ListReviewThreadComments",
        &[json!({"answer": true})],
    );
    enqueue_payloads(
        &core,
        "GetPullRequestDiff",
        &[Value::Null, json!({"patch": "ok"})],
    );
    assert!(block_on(core.pull_request_info("conv_a", Some(URL))).is_ok());
    assert!(matches!(
        block_on(core.host_resource_read_at(&format!("{LEGACY}/labels"), &[], &[])),
        Err(SessionError::Rejected { status: 501, .. })
    ));
    assert_eq!(
        block_on(core.host_resource_read_at(
            &format!("{LEGACY}/review-threads/t1/comments"),
            &[],
            &[("pr_url", URL.to_owned()), ("after", "p2".to_owned())]
        ))
        .unwrap(),
        json!({"answer": true})
    );
    assert!(matches!(
        block_on(core.host_resource_read_at(&format!("{LEGACY}/diff"), &["src", "lib.rs"], &[])),
        Err(SessionError::MalformedResponse { .. })
    ));
    assert_eq!(
        block_on(core.host_resource_read_at(
            &format!("{LEGACY}/diff"),
            &["src", "lib.rs"],
            &[("previous_path", "old.rs".to_owned())]
        ))
        .unwrap(),
        json!({"patch": "ok"})
    );

    let head = "a".repeat(40);
    let base = "b".repeat(40);
    enqueue_payloads(
        &core,
        "ComparePullRequestRange",
        &[
            json!({}),
            json!({"patch": "", "head_sha": base}),
            json!({"patch": "", "head_sha": head, "pr_url": URL}),
        ],
    );
    for _ in 0..2 {
        assert!(matches!(
            block_on(core.pull_request_compare_diff("conv_a", URL, &base, &head)),
            Err(SessionError::MalformedResponse { .. })
        ));
    }
    assert_eq!(
        block_on(core.pull_request_compare_diff("conv_a", URL, &base, &head))
            .unwrap()
            .patch,
        ""
    );
    let calls = core.transport().taken();
    assert!(calls.iter().filter(|r| r.url.contains(PREFIX)).all(|r| {
        r.headers
            .contains(&HttpHeader::new("Connect-Protocol-Version", "1"))
    }));
    assert!(!calls.iter().any(|r| r.url.contains(LEGACY)));
}

#[test]
#[allow(clippy::too_many_lines, reason = "consolidated scenario test")]
fn host_merge_reply_and_lifecycle_writes_validate_receipts_without_legacy_fallback() {
    let core = host_pr_core(&[
        "MergePullRequestAsAccount",
        "ReplyToReviewThread",
        "SetPullRequestState",
        "SetPullRequestDraft",
    ]);
    enqueue_payloads(
        &core,
        "MergePullRequestAsAccount",
        &[json!({}), json!({"pr_url": URL})],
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
    assert_eq!(merge(), Ok(()));
    assert_eq!(
        body_json(core.transport().taken().last().unwrap()),
        json!({"pr_url": URL, "merge_method": "squash", "expected_head_oid": "head-a", "account": "reviewer"})
    );
    assert!(matches!(
        block_on(core.merge_pull_request("conv_a", URL, MergeMethod::Squash, "head-a")),
        Err(SessionError::Rejected { status: 501, .. })
    ));

    core.transport().enqueue(
        "POST",
        &format!("{PREFIX}ReplyToReviewThread"),
        vec![
            Reply::json(500, r#"{"code":"internal"}"#),
            Reply::json(200, r#"{"payload":{"comment":null}}"#),
        ],
    );
    for _ in 0..2 {
        assert!(matches!(
            block_on(core.reply_to_review_thread("conv_a", URL, "thread-a", "LGTM")),
            Err(SessionError::DeliveryUncertain { .. })
        ));
    }

    for (change, method, field, value, ok) in [
        (
            LifecycleChange::Close,
            "SetPullRequestState",
            "state",
            json!("closed"),
            json!({"object":"session.github.pr_state","pr_url":URL,"state":"CLOSED"}),
        ),
        (
            LifecycleChange::MarkReady,
            "SetPullRequestDraft",
            "draft",
            json!(false),
            json!({"object":"session.github.pr_draft","pr_url":URL,"is_draft":false}),
        ),
    ] {
        let mut wrong = ok.clone();
        wrong["pr_url"] = "https://example.org/o/r/pull/9".into();
        enqueue_payloads(&core, method, &[wrong, ok]);
        assert!(matches!(
            block_on(core.change_pull_request_lifecycle("conv_a", URL, change)),
            Err(SessionError::DeliveryUncertain { .. })
        ));
        block_on(core.change_pull_request_lifecycle("conv_a", URL, change)).unwrap();
        assert_eq!(
            body_json(core.transport().taken().last().unwrap()),
            json!({"pr_url": URL, field: value})
        );
    }
    assert!(
        !core
            .transport()
            .taken()
            .iter()
            .any(|r| r.url.contains(LEGACY))
    );
}

#[test]
#[allow(clippy::too_many_lines, reason = "consolidated scenario test")]
fn host_pending_review_reads_and_writes_validate_counts_and_receipts() {
    let core = host_pr_core(&[
        "GetPendingReview",
        "AddPendingReviewComment",
        "UpdatePendingReviewComment",
        "SubmitPendingReview",
    ]);
    let draft = json!({"id":"draft-a","body":"Earlier draft","can_update":true,"can_delete":true});
    let mut page = json!({"object":"session.github.pr_pending_review","head_sha":"head-a","review":{"id":"review-a","body":"","commit_oid":"head-a","read_count":1,"comment_count":2},"threads":[{"path":"notes.md","line":3,"comments":{"data":[draft]}}],"unplaced":[],"complete":false});
    let partial = page.clone();
    page["complete"] = true.into();
    let bad_count = page.clone();
    page["review"]["read_count"] = 2.into();
    page["unplaced"] = json!([draft]);
    enqueue_payloads(&core, "GetPendingReview", &[partial, bad_count, page]);
    let received = block_on(core.pending_pull_request_review("conv_a", URL)).unwrap();
    assert!(
        !received.complete
            && received.review.unwrap().comment_count == 2
            && received.drafts[0].path.as_deref() == Some("notes.md")
    );
    for _ in 0..2 {
        assert!(matches!(
            block_on(core.pending_pull_request_review("conv_a", URL)),
            Err(SessionError::MalformedResponse { .. })
        ));
    }
    assert!(matches!(
        block_on(core.change_pending_pull_request_review(
            "conv_a",
            URL,
            &PendingChange::Start {
                commit: "head-a".into()
            }
        )),
        Err(SessionError::Rejected { status: 501, .. })
    ));

    let cases = [
        (
            "UpdatePendingReviewComment",
            PendingChange::Edit {
                review: "review-a".into(),
                comment: "draft-a".into(),
                digest: "orig".into(),
                body: "Rev".into(),
            },
            json!({"pr_url": URL, "comment_id": "draft-a", "body": "Rev"}),
            json!({"pr_url": URL, "pending_review_id": "review-a", "comment_node_id": "draft-a", "expected_body_sha256": "orig", "body": "Rev"}),
        ),
        (
            "AddPendingReviewComment",
            PendingChange::Reply {
                review: "review-a".into(),
                head: "head-a".into(),
                thread: "thread-a".into(),
                body: "Rep".into(),
            },
            json!({"pr_url": URL, "review_id": "review-a", "thread_id": "thread-a", "comment": {"id": "new", "body": "Rep"}}),
            json!({"pr_url": URL, "pending_review_id": "review-a", "expected_head_oid": "head-a", "in_reply_to_thread_id": "thread-a", "body": "Rep"}),
        ),
        (
            "SubmitPendingReview",
            PendingChange::Submit {
                review: "review-a".into(),
                commit: "head-a".into(),
                event: Event::RequestChanges,
                body: "Fix".into(),
            },
            json!({"pr_url": URL, "event": "REQUEST_CHANGES", "state": "CHANGES_REQUESTED", "review": {"id": "review-a", "state": "CHANGES_REQUESTED", "commit_oid": "head-a"}}),
            json!({"pr_url": URL, "pending_review_id": "review-a", "commit_oid": "head-a", "event": "REQUEST_CHANGES", "body": "Fix"}),
        ),
    ];
    for (method, change, ok, expected_req) in cases {
        let mut wrong = ok.clone();
        match method {
            "UpdatePendingReviewComment" => wrong["comment_id"] = "other".into(),
            "AddPendingReviewComment" => wrong["thread_id"] = "other".into(),
            _ => wrong["review"]["state"] = "PENDING".into(),
        }
        enqueue_payloads(&core, method, &[wrong, ok]);
        assert!(matches!(
            block_on(core.change_pending_pull_request_review("conv_a", URL, &change)),
            Err(SessionError::DeliveryUncertain { .. })
        ));
        block_on(core.change_pending_pull_request_review("conv_a", URL, &change)).unwrap();
        assert_eq!(
            body_json(core.transport().taken().last().unwrap()),
            expected_req
        );
    }
}

#[test]
fn merge_queue_binds_receipts_to_membership_and_head() {
    let core = host_pr_core(&["GetMergeQueue", "EnqueuePullRequest", "DequeuePullRequest"]);
    let mq = |queued: bool, head: &str| json!({"object":"session.github.merge_queue","pr_url":URL,"enabled":true,"queued":queued,"head_sha":head,"position":3,"state":"QUEUED"});
    enqueue_payloads(
        &core,
        "EnqueuePullRequest",
        &[mq(false, "head-a"), mq(true, "head-b"), mq(true, "head-a")],
    );
    for _ in 0..2 {
        assert!(matches!(
            block_on(core.change_pull_request_queue("conv_a", URL, Some("head-a"))),
            Err(SessionError::DeliveryUncertain { .. })
        ));
    }
    let queued = block_on(core.change_pull_request_queue("conv_a", URL, Some("head-a"))).unwrap();
    assert_eq!((queued.queued, queued.position), (Some(true), Some(3)));
    enqueue_payloads(&core, "DequeuePullRequest", &[mq(false, "head-a")]);
    assert_eq!(
        block_on(core.change_pull_request_queue("conv_a", URL, None))
            .unwrap()
            .position,
        None
    );
    enqueue_payloads(
        &core,
        "GetMergeQueue",
        &[
            mq(false, "head-a"),
            json!({"object":"session.github.merge_queue","pr_url":URL,"queued":"true"}),
        ],
    );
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
}

#[test]
#[allow(clippy::too_many_lines, reason = "consolidated scenario test")]
fn published_actions_and_comment_rights_enforce_provider_receipts() {
    let core = host_pr_core(&[
        "EnableAutoMerge",
        "SetReviewThreadResolved",
        "EditComment",
        "DeleteComment",
        "AddReaction",
        "SubmitReviewVerdict",
    ]);

    let actions = [
        (
            "EnableAutoMerge",
            PubChange::AutoMerge(MergeMethod::Squash, "abc"),
            json!({"object":"session.github.pr_auto_merge_batch","results":[{"pr_url":URL,"enabled_at":"now"}]}),
        ),
        (
            "SetReviewThreadResolved",
            PubChange::Resolution("thread-a", true),
            json!({"object":"session.github.review_thread_resolution","pr_url":URL,"thread_id":"thread-a","resolved":true}),
        ),
        (
            "EditComment",
            PubChange::Edit {
                inline: false,
                number: 7,
                original: "before",
                body: "after",
            },
            json!({"object":"session.github.comment_edit","pr_url":URL,"comment_id":7,"body":"after"}),
        ),
        (
            "DeleteComment",
            PubChange::Delete(true, 7),
            json!({"object":"session.github.comment_deleted","pr_url":URL,"comment_id":7}),
        ),
        (
            "AddReaction",
            PubChange::React(false, 7, "HEART", true),
            json!({"object":"session.github.reaction","pr_url":URL,"comment_id":7,"content":"HEART","reacted":true}),
        ),
        (
            "SubmitReviewVerdict",
            PubChange::Review(Event::Approve, "abc", ""),
            json!({"object":"session.github.pr_review","pr_url":URL,"review":{"id":"r2","state":"APPROVED","body":"","commit_oid":"abc"}}),
        ),
    ];
    for (method, change, ok) in actions {
        let mut wrong = ok.clone();
        if method == "EnableAutoMerge" {
            wrong["results"][0]["pr_url"] = "other".into();
        } else {
            wrong["pr_url"] = "other".into();
        }
        enqueue_payloads(&core, method, &[wrong, ok]);
        assert!(matches!(
            block_on(core.publish_pull_request_change("conv_a", URL, change)),
            Err(SessionError::DeliveryUncertain { .. })
        ));
        block_on(core.publish_pull_request_change("conv_a", URL, change)).unwrap();
        let sent = body_json(core.transport().taken().last().unwrap());
        if method == "EditComment" {
            assert_eq!(sent["expected_body_sha256"].as_str().unwrap().len(), 64);
        }
    }
    enqueue_payloads(
        &core,
        "EnableAutoMerge",
        &[
            json!({"object":"session.github.pr_auto_merge_batch","results":[{"pr_url":URL,"error":"Refused","unconfirmed":false}]}),
            json!({"object":"session.github.pr_auto_merge_batch","results":[{"pr_url":URL,"error":"Refused","unconfirmed":true}]}),
        ],
    );
    assert!(matches!(
        block_on(core.publish_pull_request_change(
            "conv_a",
            URL,
            PubChange::AutoMerge(MergeMethod::Merge, "abc")
        )),
        Err(SessionError::Rejected { status: 422, .. })
    ));
    assert!(matches!(
        block_on(core.publish_pull_request_change(
            "conv_a",
            URL,
            PubChange::AutoMerge(MergeMethod::Merge, "abc")
        )),
        Err(SessionError::DeliveryUncertain { .. })
    ));

    // Comment publication rights check authorship, reaction state, and safe JS integer bounds.
    let mut item = json!({"database_id":7,"viewer_did_author":false,"can_delete":true,"can_update":true,"can_react":true,"reactions":[{"content":"HEART","count":2,"viewer_reacted":true}]});
    let first = decode_comment(item.as_object().unwrap())
        .unwrap()
        .publication
        .unwrap();
    assert!(!first.can_delete && !first.can_edit && first.can_react);
    item["viewer_did_author"] = true.into();
    item["database_id"] = json!(1_u64 << 53);
    assert!(
        decode_comment(item.as_object().unwrap())
            .unwrap()
            .publication
            .is_none()
    );
}

#[test]
#[allow(clippy::too_many_lines, reason = "consolidated scenario test")]
fn discovery_reviewer_search_completions_and_attachment_uploads_bind_to_pr() {
    let core = host_pr_core(&[
        "ListBranchPullRequests",
        "LookupPullRequest",
        "GetPullRequestListStats",
        "SearchReviewers",
        "SearchCompletions",
        "UploadAttachment",
    ]);
    let row =
        json!({"url": URL, "number": 7, "state": "OPEN", "title": "Matching", "is_draft": true});
    enqueue_payloads(
        &core,
        "ListBranchPullRequests",
        &[
            json!({"object":"list","data":[row,{"url":"https://example.org/r/7","number":7}],"has_more":false}),
        ],
    );
    let found = block_on(core.branch_pull_requests("conv_a", "topic")).unwrap();
    assert!(
        found.has_more
            && found.items.len() == 1
            && found.items[0].status == PullRequestStatus::Draft
    );

    let mut lookup = row;
    lookup["object"] = "session.github.pull_request_lookup".into();
    let mut wrong_lookup = lookup.clone();
    wrong_lookup["url"] = "https://example.org/o/r/pull/8".into();
    enqueue_payloads(&core, "LookupPullRequest", &[lookup, wrong_lookup]);
    assert_eq!(
        block_on(core.lookup_pull_request("conv_a", URL))
            .unwrap()
            .number,
        7
    );
    assert!(block_on(core.lookup_pull_request("conv_a", URL)).is_err());

    enqueue_payloads(
        &core,
        "GetPullRequestListStats",
        &[
            json!({"object":"list","data":[{"url":URL,"additions":12,"deletions":3}]}),
            json!({"object":"list","data":[{"url":"https://example.org/o/r/pull/8","additions":1}]}),
        ],
    );
    assert_eq!(
        block_on(core.pull_request_list_stats("conv_a", &[URL.to_owned()])).unwrap()[0].additions,
        Some(12)
    );
    assert!(block_on(core.pull_request_list_stats("conv_a", &[URL.to_owned()])).is_err());
    assert!(
        block_on(core.pull_request_list_stats(
            "conv_a",
            &[URL.to_owned(), "https://example.com/a/b/pull/2".into()]
        ))
        .is_err()
    );

    enqueue_payloads(
        &core,
        "SearchReviewers",
        &[
            json!({"object":"list","data":[{"login":"team-a","kind":"team","name":"Team A"}],"has_more":true}),
        ],
    );
    let reviewers = block_on(core.search_pull_request_reviewers("conv_a", URL, "team")).unwrap();
    assert!(reviewers.has_more && reviewers.items[0].login == "team-a");

    enqueue_payloads(
        &core,
        "SearchCompletions",
        &[
            json!({"kind":"reference","pull_requests":[{"url":URL,"number":7,"title":"Notes","state":"OPEN"},{"url":"https://example.org/other/repo/pull/3","number":3,"state":"OPEN"}]}),
            json!({"kind":"mention","people":[{"login":"reader","name":"Reader"},{"login":"bad name"}]}),
        ],
    );
    assert_eq!(
        block_on(core.pull_request_completions("conv_a", URL, true, "Notes")).unwrap()[0].insert,
        "#7"
    );
    assert_eq!(
        block_on(core.pull_request_completions("conv_a", URL, false, "read")).unwrap()[0].insert,
        "@reader"
    );

    enqueue_payloads(
        &core,
        "UploadAttachment",
        &[
            json!({"object":"session.github.pr_attachment","url":"https://example.com/user-attachments/assets/a1","name":"picture.png","content_type":"image/png"}),
            json!({"object":"session.github.pr_attachment","url":"https://example.org/user-attachments/assets/ac-dc","name":"picture.png","content_type":"image/png"}),
        ],
    );
    let upload = || {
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
        upload(),
        Err(SessionError::DeliveryUncertain { .. })
    ));
    assert_eq!(
        upload().unwrap().url,
        "https://example.org/user-attachments/assets/ac-dc"
    );
    assert_eq!(
        body_json(core.transport().taken().last().unwrap()),
        json!({"pr_url": URL, "name": "picture.png", "content": "YWJj"})
    );
}
