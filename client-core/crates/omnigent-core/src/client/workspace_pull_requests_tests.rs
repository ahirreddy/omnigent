//! The session's feature- and capability-gated pull request route.

#![allow(clippy::too_many_lines, reason = "consolidated test cases")]
use serde_json::{Value, json};

use super::pending_pull_request_review::{Change as Pending, Event};
use super::pull_request_detail::decode_comment;
use super::pull_request_edits::MergeMethod as M;
use super::pull_request_lifecycle::Change as Life;
use super::pull_request_publication::Change as Pub;
use super::pull_requests::PullRequestStatus;
use super::test_support::{Reply, RouteTransport, connected, core_ok, json_str, run};
use super::workspace_comparison_tests::frame;
use super::{ClientCore, SessionError as E};
use crate::http::HttpHeader;

type Core = ClientCore<RouteTransport>;

const PREFIX: &str =
    "/v1/sessions/conv_a/workspace/omnigent.api.workspace.v1alpha1.WorkspaceService/";
const LEGACY: &str = "/v1/sessions/conv_a/resources/github";
const ENABLED: &str = r#"{"features":{"pull_requests_v2":true,"workspace_sidebar_v2":true,"workspace_api_server_access":true}}"#;
const READS: &str = "GetPullRequest ListPullRequestFiles GetPullRequestDiff ListPullRequestCommits ListReviewThreads ListReviewThreadComments";
const URL: &str = "https://example.org/o/r/pull/7";
const ATT: &str = "https://github.com/user-attachments/assets/12345678-aaaa-bbbb-cccc-123456789abc";

#[allow(clippy::needless_pass_by_value, reason = "test helper consumes result")]
fn uncertain<T>(r: Result<T, E>) {
    assert!(matches!(r, Err(E::DeliveryUncertain { .. })));
}
#[allow(clippy::needless_pass_by_value, reason = "test helper consumes result")]
fn malformed<T>(r: Result<T, E>) {
    assert!(matches!(r, Err(E::MalformedResponse { .. })));
}
#[allow(clippy::needless_pass_by_value, reason = "test helper consumes result")]
fn rejected<T>(r: Result<T, E>, code: u16) {
    assert!(matches!(r, Err(E::Rejected { status, .. }) if status == code));
}
fn caps(list: &str) -> String {
    let methods: Vec<&str> = list.split_whitespace().collect();
    json!({"capabilities": methods}).to_string()
}
fn host_pr_core(extra: &str) -> Core {
    let c = core_ok("/v1/info", ENABLED);
    run(c.panel_features()).unwrap();
    c.transport().on_ok(
        "POST",
        &format!("{PREFIX}GetCapabilities"),
        caps(&format!("{READS} {extra}")),
    );
    c
}
fn q(c: &Core, method: &str, items: &[&str]) {
    let path = format!("{PREFIX}{method}");
    let bodies = items
        .iter()
        .map(|p| format!(r#"{{"payload":{}}}"#, p.replace("$U", URL)));
    c.transport().queue_ok("POST", &path, bodies);
}
fn stream(mime: &str, end: &Value) -> Reply {
    let meta = json!({"metadata":{"contentType":mime,"size":"3"},"data":"AQI="});
    let body = [
        frame(0, &meta),
        frame(0, &json!({"data":"Aw=="})),
        frame(2, end),
    ]
    .concat();
    Reply::Typed {
        status: 200,
        content_type: "application/connect+json".into(),
        body,
    }
}

#[test]
fn pr_image_streaming_and_host_gating() {
    let c = connected(RouteTransport::local());
    let t = c.transport();
    let pr = "https://github.com/o/r/pull/7/files?view=unified#discussion";
    let read = |p: &str, img: &str| run(c.read_pull_request_image("conv_a", p, img));
    assert!(
        read(
            "https://github.com/o/r/pull/7",
            &ATT.replace("github.com", "example.com")
        )
        .is_err()
    );
    assert!(read(URL, ATT).is_err());

    let m = "ReadPullRequestImage";
    let g_list = [caps(READS), caps(&format!("{READS} {m}"))];
    t.ok("/v1/info", ENABLED)
        .queue_ok("POST", &format!("{PREFIX}GetCapabilities"), g_list);
    run(c.panel_features()).unwrap();
    rejected(read(pr, ATT), 501);
    run(c.pull_request_host_methods("conv_a")).unwrap();
    let end = json!({"error":{"code":"permission_denied"}});
    t.enqueue(
        "POST",
        &format!("{PREFIX}{m}"),
        vec![
            stream("image/png", &json!({})),
            stream("image/svg+xml", &json!({})),
            stream("image/gif", &end),
        ],
    );
    assert_eq!(read(pr, &ATT.to_uppercase()).unwrap(), [1, 2, 3]);
    assert!(read(pr, ATT).is_err() && read(pr, ATT).is_err());
    let call = t.taken().into_iter().find(|r| r.url.ends_with(m)).unwrap();
    let body = call.body.as_deref().unwrap();
    let want = json!({"pr_url": "https://github.com/o/r/pull/7", "image_url": ATT});
    assert!(body[0] == 0 && serde_json::from_slice::<Value>(&body[5..]).unwrap() == want);

    let c = host_pr_core("ComparePullRequestRange");
    q(&c, "GetPullRequest", &[r#"{"available":false}"#]);
    q(&c, "GetPullRequestDiff", &["null", r#"{"patch":"ok"}"#]);
    assert!(run(c.pull_request_info("conv_a", Some(URL))).is_ok());
    let at =
        |s: &str, segs: &[&str]| run(c.host_resource_read_at(&format!("{LEGACY}/{s}"), segs, &[]));
    rejected(at("labels", &[]), 501);
    malformed(at("diff", &["src", "lib.rs"]));
    assert_eq!(
        at("diff", &["src", "lib.rs"]).unwrap(),
        json!({"patch": "ok"})
    );
    let (head, base) = ("a".repeat(40), "b".repeat(40));
    let c1 = format!(r#"{{"patch":"","head_sha":"{base}"}}"#);
    let c2 = format!(r#"{{"patch":"","head_sha":"{head}","pr_url":"$U"}}"#);
    q(&c, "ComparePullRequestRange", &[&c1, &c2]);
    malformed(run(c.pull_request_compare_diff("conv_a", URL, &base, &head)));
    assert_eq!(
        run(c.pull_request_compare_diff("conv_a", URL, &base, &head))
            .unwrap()
            .patch,
        ""
    );
    let calls = c.transport().taken();
    let hdr = HttpHeader::new("Connect-Protocol-Version", "1");
    assert!(
        calls
            .iter()
            .filter(|r| r.url.contains(PREFIX))
            .all(|r| r.headers.contains(&hdr))
    );
    assert!(!calls.iter().any(|r| r.url.contains(LEGACY)));
}

#[test]
fn host_writes_pending_review_and_merge_queue() {
    let extra = "MergePullRequestAsAccount SetPullRequestState SetPullRequestDraft";
    let c = host_pr_core(extra);
    q(
        &c,
        "MergePullRequestAsAccount",
        &["{}", r#"{"pr_url":"$U"}"#],
    );
    let merge = || run(c.merge_pull_request_as("conv_a", URL, M::Squash, "head-a", Some("rev")));
    uncertain(merge());
    assert_eq!(merge(), Ok(()));
    rejected(
        run(c.merge_pull_request("conv_a", URL, M::Squash, "head-a")),
        501,
    );
    let ok = r#"{"object":"session.github.pr_state","pr_url":"$U","state":"CLOSED"}"#;
    q(&c, "SetPullRequestState", &[&ok.replace("$U", "other"), ok]);
    uncertain(run(c.change_pull_request_lifecycle(
        "conv_a",
        URL,
        Life::Close,
    )));
    run(c.change_pull_request_lifecycle("conv_a", URL, Life::Close)).unwrap();

    let extra =
        "GetPendingReview AddPendingReviewComment UpdatePendingReviewComment SubmitPendingReview";
    let c = host_pr_core(extra);
    let d = r#"{"id":"draft-a","body":"Earlier","can_update":true,"can_delete":true}"#;
    let p1 = format!(
        r#"{{"object":"session.github.pr_pending_review","head_sha":"head-a","review":{{"id":"review-a","body":"","commit_oid":"head-a","read_count":1,"comment_count":2}},"threads":[{{"path":"notes.md","line":3,"comments":{{"data":[{d}]}}}}],"unplaced":[],"complete":false}}"#
    );
    q(
        &c,
        "GetPendingReview",
        &[
            &p1,
            &p1.replace(r#""complete":false"#, r#""complete":true"#),
        ],
    );
    let rec = run(c.pending_pull_request_review("conv_a", URL)).unwrap();
    assert!(!rec.complete && rec.drafts[0].path.as_deref() == Some("notes.md"));
    malformed(run(c.pending_pull_request_review("conv_a", URL)));
    let apply = |ch: &Pending| run(c.change_pending_pull_request_review("conv_a", URL, ch));
    rejected(
        apply(&Pending::Start {
            commit: "head-a".into(),
        }),
        501,
    );
    let sub = Pending::Submit {
        review: "review-a".into(),
        commit: "head-a".into(),
        event: Event::RequestChanges,
        body: "Fix".into(),
    };
    let ok = r#"{"pr_url":"$U","event":"REQUEST_CHANGES","state":"CHANGES_REQUESTED","review":{"id":"review-a","state":"CHANGES_REQUESTED","commit_oid":"head-a"}}"#;
    q(
        &c,
        "SubmitPendingReview",
        &[&ok.replace("CHANGES_REQUESTED", "PENDING"), ok],
    );
    uncertain(apply(&sub));
    apply(&sub).unwrap();

    let c = host_pr_core("GetMergeQueue EnqueuePullRequest DequeuePullRequest");
    let mq = |on: bool, h: &str| {
        format!(
            r#"{{"object":"session.github.merge_queue","pr_url":"$U","enabled":true,"queued":{on},"head_sha":"{h}","position":3,"state":"QUEUED"}}"#
        )
    };
    let (a, ok) = (mq(false, "head-a"), mq(true, "head-a"));
    q(&c, "EnqueuePullRequest", &[&a, &mq(true, "head-b"), &ok]);
    let set = |h| run(c.change_pull_request_queue("conv_a", URL, h));
    uncertain(set(Some("head-a")));
    uncertain(set(Some("head-a")));
    assert_eq!(set(Some("head-a")).unwrap().position, Some(3));
    q(&c, "DequeuePullRequest", &[&a]);
    assert_eq!(set(None).unwrap().position, None);
    q(
        &c,
        "GetMergeQueue",
        &[r#"{"object":"session.github.merge_queue","pr_url":"$U","queued":"true"}"#],
    );
    malformed(run(c.pull_request_merge_queue("conv_a", URL)));
}

#[test]
fn published_actions_comment_rights_and_discovery() {
    let extra = "EnableAutoMerge SetReviewThreadResolved EditComment DeleteComment AddReaction SubmitReviewVerdict";
    let c = host_pr_core(extra);
    let pub_ch = |ch: Pub<'_>| run(c.publish_pull_request_change("conv_a", URL, ch));
    let chk = |m: &str, ch: Pub<'_>, ok: &str| {
        q(&c, m, &[&ok.replace("$U", "other"), ok]);
        uncertain(pub_ch(ch));
        pub_ch(ch).unwrap();
    };
    chk(
        "EnableAutoMerge",
        Pub::AutoMerge(M::Squash, "abc"),
        r#"{"object":"session.github.pr_auto_merge_batch","results":[{"pr_url":"$U","enabled_at":"now"}]}"#,
    );
    chk(
        "SetReviewThreadResolved",
        Pub::Resolution("t", true),
        r#"{"object":"session.github.review_thread_resolution","pr_url":"$U","thread_id":"t","resolved":true}"#,
    );
    let edit = Pub::Edit {
        inline: false,
        number: 7,
        original: "a",
        body: "b",
    };
    chk(
        "EditComment",
        edit,
        r#"{"object":"session.github.comment_edit","pr_url":"$U","comment_id":7,"body":"b"}"#,
    );
    chk(
        "DeleteComment",
        Pub::Delete(true, 7),
        r#"{"object":"session.github.comment_deleted","pr_url":"$U","comment_id":7}"#,
    );
    chk(
        "AddReaction",
        Pub::React(false, 7, "HEART", true),
        r#"{"object":"session.github.reaction","pr_url":"$U","comment_id":7,"content":"HEART","reacted":true}"#,
    );
    chk(
        "SubmitReviewVerdict",
        Pub::Review(Event::Approve, "abc", ""),
        r#"{"object":"session.github.pr_review","pr_url":"$U","review":{"id":"r2","state":"APPROVED","body":"","commit_oid":"abc"}}"#,
    );

    let e1 = r#"{"object":"session.github.pr_auto_merge_batch","results":[{"pr_url":"$U","error":"No","unconfirmed":false}]}"#;
    q(&c, "EnableAutoMerge", &[e1, &e1.replace("false", "true")]);
    rejected(pub_ch(Pub::AutoMerge(M::Merge, "abc")), 422);
    uncertain(pub_ch(Pub::AutoMerge(M::Merge, "abc")));

    let mut item = json_str(
        r#"{"database_id":7,"viewer_did_author":false,"can_delete":true,"can_update":true,"can_react":true,"reactions":[]}"#,
    );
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

    let extra = "ListBranchPullRequests LookupPullRequest GetPullRequestListStats SearchReviewers SearchCompletions UploadAttachment";
    let c = host_pr_core(extra);
    let list = r#"{"object":"list","data":[{"url":"$U","number":7,"state":"OPEN","title":"M","is_draft":true},{"url":"https://example.org/r/7","number":7}],"has_more":false}"#;
    q(&c, "ListBranchPullRequests", &[list]);
    let f = run(c.branch_pull_requests("conv_a", "topic")).unwrap();
    assert!(f.has_more && f.items.len() == 1 && f.items[0].status == PullRequestStatus::Draft);
    let l1 = r#"{"object":"session.github.pull_request_lookup","url":"$U","number":7,"state":"OPEN","title":"M","is_draft":true}"#;
    q(
        &c,
        "LookupPullRequest",
        &[l1, &l1.replace("$U", "https://example.org/o/r/pull/8")],
    );
    assert_eq!(run(c.lookup_pull_request("conv_a", URL)).unwrap().number, 7);
    assert!(run(c.lookup_pull_request("conv_a", URL)).is_err());
    q(
        &c,
        "GetPullRequestListStats",
        &[r#"{"object":"list","data":[{"url":"$U","additions":12,"deletions":3}]}"#],
    );
    assert_eq!(
        run(c.pull_request_list_stats("conv_a", &[URL.to_owned()])).unwrap()[0].additions,
        Some(12)
    );
    q(
        &c,
        "SearchReviewers",
        &[
            r#"{"object":"list","data":[{"login":"team-a","kind":"team","name":"Team A"}],"has_more":true}"#,
        ],
    );
    assert_eq!(
        run(c.search_pull_request_reviewers("conv_a", URL, "team"))
            .unwrap()
            .items[0]
            .login,
        "team-a"
    );
    let c1 = r#"{"kind":"reference","pull_requests":[{"url":"$U","number":7,"title":"Notes","state":"OPEN"}]}"#;
    let c2 =
        r#"{"kind":"mention","people":[{"login":"reader","name":"Reader"},{"login":"bad name"}]}"#;
    q(&c, "SearchCompletions", &[c1, c2]);
    assert_eq!(
        run(c.pull_request_completions("conv_a", URL, true, "Notes")).unwrap()[0].insert,
        "#7"
    );
    assert_eq!(
        run(c.pull_request_completions("conv_a", URL, false, "read")).unwrap()[0].insert,
        "@reader"
    );
    let a1 = r#"{"object":"session.github.pr_attachment","url":"https://example.com/user-attachments/assets/a1","name":"p.png","content_type":"image/png"}"#;
    let a2 = r#"{"object":"session.github.pr_attachment","url":"https://example.com/user-attachments/assets/ac-dc","name":"p.png","content_type":"image/png"}"#;
    q(&c, "UploadAttachment", &[a1, a2]);
    let up =
        || run(c.upload_pull_request_attachment("conv_a", URL, "p.png", "image/png", b"abc", "b"));
    uncertain(up());
    assert_eq!(
        up().unwrap().url,
        "https://example.com/user-attachments/assets/ac-dc"
    );
}
