//! The session's feature- and capability-gated pull request route.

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

fn err<T>(r: Result<T, E>) -> E {
    r.err().unwrap()
}
fn uncertain<T>(r: Result<T, E>) {
    assert!(matches!(err(r), E::DeliveryUncertain { .. }));
}
fn malformed<T>(r: Result<T, E>) {
    assert!(matches!(err(r), E::MalformedResponse { .. }));
}
fn rejected<T>(r: Result<T, E>, code: u16) {
    assert!(matches!(err(r), E::Rejected { status, .. } if status == code));
}
fn caps(list: &str) -> String {
    let methods: Vec<&str> = list.split_whitespace().collect();
    json!({"capabilities": methods}).to_string()
}
fn host_pr_core(extra: &str) -> Core {
    let c = core_ok("/v1/info", ENABLED);
    run(c.panel_features()).unwrap();
    let path = format!("{PREFIX}GetCapabilities");
    let body = caps(&format!("{READS} {extra}"));
    c.transport().on_ok("POST", &path, body);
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
fn pr_image_streaming_enforces_grants_mime_and_target_validation() {
    let c = connected(RouteTransport::local());
    let t = c.transport();
    let initial = t.taken().len();
    let pr = "https://github.com/o/r/pull/7/files?view=unified#discussion";
    let read = |p: &str, img: &str| run(c.read_pull_request_image("conv_a", p, img));
    let gh_pr = "https://github.com/o/r/pull/7";
    assert!(read(gh_pr, &ATT.replace("github.com", "example.com")).is_err());
    assert!(read(gh_pr, &format!("{ATT}?variant=small")).is_err());
    assert!(read(gh_pr, &ATT.replace("user-attachments/", "other/")).is_err());
    assert!(read(URL, ATT).is_err() && read("https://github.com/o/r/issues/7", ATT).is_err());
    assert!(read("https://github.com/o/r/pull/0", ATT).is_err());
    assert_eq!(t.taken().len(), initial);

    let m = "ReadPullRequestImage";
    let g_path = format!("{PREFIX}GetCapabilities");
    let g_list = [caps(READS), caps(&format!("{READS} {m}"))];
    t.ok("/v1/info", ENABLED).queue_ok("POST", &g_path, g_list);
    run(c.panel_features()).unwrap();
    rejected(read(pr, ATT), 501);
    run(c.pull_request_host_methods("conv_a")).unwrap();
    let end = json!({"error":{"code":"permission_denied"}});
    let r = vec![
        stream("image/png", &json!({})),
        stream("image/svg+xml", &json!({})),
        stream("image/gif", &end),
        Reply::json(403, "{}"),
        Reply::json(302, ""),
    ];
    t.enqueue("POST", &format!("{PREFIX}{m}"), r);
    assert_eq!(read(pr, &ATT.to_uppercase()).unwrap(), [1, 2, 3]);
    for _ in 0..4 {
        assert!(read(pr, ATT).is_err());
    }
    let taken = t.taken();
    let calls: Vec<_> = taken.iter().filter(|r| r.url.ends_with(m)).collect();
    assert_eq!(calls.len(), 5);
    let body = calls[0].body.as_deref().unwrap();
    let want = json!({"pr_url": gh_pr, "image_url": ATT});
    assert!(body[0] == 0 && serde_json::from_slice::<Value>(&body[5..]).unwrap() == want);
    assert!(
        taken
            .iter()
            .all(|r| !r.url.starts_with("https://github.com"))
    );
}

#[test]
fn host_pr_gating_connect_routing_errors_and_stack_range() {
    let c = connected(RouteTransport::local());
    let t = c.transport();
    let grants = format!("{PREFIX}GetCapabilities");
    let methods = || run(c.pull_request_host_methods("conv_a"));
    for miss in "pull_requests_v2 workspace_sidebar_v2 workspace_api_server_access".split(' ') {
        let mut info = json_str(ENABLED);
        info["features"][miss] = false.into();
        t.ok("/v1/info", info.to_string());
        assert!(!run(c.panel_features()).unwrap().host_pull_requests);
        assert_eq!(methods(), Ok(Vec::new()));
    }
    let partial = caps(READS.split_once(' ').unwrap().1);
    let g_rep = [(200, partial), (503, r#"{"code":"unavailable"}"#.into())];
    t.ok("/v1/info", ENABLED).queue("POST", &grants, g_rep);
    t.on_ok("GET", LEGACY, r#"{"available":false}"#);
    assert!(run(c.panel_features()).unwrap().host_pull_requests);
    assert_eq!(methods(), Ok(Vec::new()));
    assert!(run(c.pull_request_info("conv_a", Some(URL))).is_ok());
    assert!(matches!(err(methods()), E::HostOffline { .. }));

    let c = host_pr_core("ComparePullRequestRange");
    q(&c, "GetPullRequest", &[r#"{"available":false}"#]);
    q(&c, "ListReviewThreadComments", &[r#"{"answer":true}"#]);
    q(&c, "GetPullRequestDiff", &["null", r#"{"patch":"ok"}"#]);
    assert!(run(c.pull_request_info("conv_a", Some(URL))).is_ok());
    let at = |s: &str, segs: &[&str], qs: &[(&str, String)]| {
        run(c.host_resource_read_at(&format!("{LEGACY}/{s}"), segs, qs))
    };
    rejected(at("labels", &[], &[]), 501);
    let q1 = [("pr_url", URL.into()), ("after", "p2".into())];
    let got = at("review-threads/t1/comments", &[], &q1).unwrap();
    assert_eq!(got, json!({"answer": true}));
    malformed(at("diff", &["src", "lib.rs"], &[]));
    let q2 = [("previous_path", "old.rs".into())];
    let diff = at("diff", &["src", "lib.rs"], &q2).unwrap();
    assert_eq!(diff, json!({"patch": "ok"}));

    let (head, base) = ("a".repeat(40), "b".repeat(40));
    let c1 = format!(r#"{{"patch":"","head_sha":"{base}"}}"#);
    let c2 = format!(r#"{{"patch":"","head_sha":"{head}","pr_url":"$U"}}"#);
    q(&c, "ComparePullRequestRange", &["{}", &c1, &c2]);
    let cmp = || run(c.pull_request_compare_diff("conv_a", URL, &base, &head));
    malformed(cmp());
    malformed(cmp());
    assert_eq!(cmp().unwrap().patch, "");
    let calls = c.transport().taken();
    let hdr = HttpHeader::new("Connect-Protocol-Version", "1");
    let ok_h = calls
        .iter()
        .filter(|r| r.url.contains(PREFIX))
        .all(|r| r.headers.contains(&hdr));
    assert!(ok_h && !calls.iter().any(|r| r.url.contains(LEGACY)));
}

#[test]
fn host_merge_reply_and_lifecycle_writes_validate_receipts_without_legacy_fallback() {
    let extra =
        "MergePullRequestAsAccount ReplyToReviewThread SetPullRequestState SetPullRequestDraft";
    let c = host_pr_core(extra);
    let t = c.transport();
    let m = "MergePullRequestAsAccount";
    q(&c, m, &["{}", r#"{"pr_url":"$U"}"#]);
    let merge =
        || run(c.merge_pull_request_as("conv_a", URL, M::Squash, "head-a", Some("reviewer")));
    uncertain(merge());
    assert_eq!(merge(), Ok(()));
    let want = r#"{"pr_url":"https://example.org/o/r/pull/7","merge_method":"squash","expected_head_oid":"head-a","account":"reviewer"}"#;
    assert_eq!(t.last_body(), json_str(want));
    rejected(
        run(c.merge_pull_request("conv_a", URL, M::Squash, "head-a")),
        501,
    );

    let r1 = (500, r#"{"code":"internal"}"#);
    let r2 = (200, r#"{"payload":{"comment":null}}"#);
    t.queue("POST", &format!("{PREFIX}ReplyToReviewThread"), [r1, r2]);
    let rep = || run(c.reply_to_review_thread("conv_a", URL, "thread-a", "LGTM"));
    uncertain(rep());
    uncertain(rep());

    let check = |ch: Life, m: &str, ok: &str, want: &str| {
        let bad = ok.replace("$U", "https://example.org/o/r/pull/9");
        q(&c, m, &[&bad, ok]);
        uncertain(run(c.change_pull_request_lifecycle("conv_a", URL, ch)));
        run(c.change_pull_request_lifecycle("conv_a", URL, ch)).unwrap();
        assert_eq!(t.last_body(), json_str(&want.replace("$U", URL)));
    };
    let ok = r#"{"object":"session.github.pr_state","pr_url":"$U","state":"CLOSED"}"#;
    let w = r#"{"pr_url":"$U","state":"closed"}"#;
    check(Life::Close, "SetPullRequestState", ok, w);
    let ok = r#"{"object":"session.github.pr_draft","pr_url":"$U","is_draft":false}"#;
    let w = r#"{"pr_url":"$U","draft":false}"#;
    check(Life::MarkReady, "SetPullRequestDraft", ok, w);
    assert!(!t.taken().iter().any(|r| r.url.contains(LEGACY)));
}

#[test]
fn host_pending_review_reads_and_writes_validate_counts_and_receipts() {
    let extra =
        "GetPendingReview AddPendingReviewComment UpdatePendingReviewComment SubmitPendingReview";
    let c = host_pr_core(extra);
    let d = r#"{"id":"draft-a","body":"Earlier draft","can_update":true,"can_delete":true}"#;
    let p1 = format!(
        r#"{{"object":"session.github.pr_pending_review","head_sha":"head-a","review":{{"id":"review-a","body":"","commit_oid":"head-a","read_count":1,"comment_count":2}},"threads":[{{"path":"notes.md","line":3,"comments":{{"data":[{d}]}}}}],"unplaced":[],"complete":false}}"#
    );
    let p2 = p1.replace(r#""complete":false"#, r#""complete":true"#);
    let p3 = p2
        .replace(r#""read_count":1"#, r#""read_count":2"#)
        .replace(r#""unplaced":[]"#, &format!(r#""unplaced":[{d}]"#));
    q(&c, "GetPendingReview", &[&p1, &p2, &p3]);
    let get = || run(c.pending_pull_request_review("conv_a", URL));
    let rec = get().unwrap();
    assert!(!rec.complete && rec.review.unwrap().comment_count == 2);
    assert_eq!(rec.drafts[0].path.as_deref(), Some("notes.md"));
    malformed(get());
    malformed(get());
    let apply = |ch: &Pending| run(c.change_pending_pull_request_review("conv_a", URL, ch));
    let start = Pending::Start {
        commit: "head-a".into(),
    };
    rejected(apply(&start), 501);

    let check = |m: &str, ch: &Pending, pat: &str, rep: &str, ok: &str, req: &str| {
        q(&c, m, &[&ok.replace(pat, rep), ok]);
        uncertain(apply(ch));
        apply(ch).unwrap();
        assert_eq!(c.transport().last_body(), json_str(&req.replace("$U", URL)));
    };
    let s = str::to_owned;
    let edit = Pending::Edit {
        review: s("review-a"),
        comment: s("draft-a"),
        digest: s("orig"),
        body: s("Rev"),
    };
    let ok = r#"{"pr_url":"$U","comment_id":"draft-a","body":"Rev"}"#;
    let req = r#"{"pr_url":"$U","pending_review_id":"review-a","comment_node_id":"draft-a","expected_body_sha256":"orig","body":"Rev"}"#;
    let m = "UpdatePendingReviewComment";
    check(m, &edit, "draft-a", "other", ok, req);
    let reply = Pending::Reply {
        review: s("review-a"),
        head: s("head-a"),
        thread: s("thread-a"),
        body: s("Rep"),
    };
    let ok = r#"{"pr_url":"$U","review_id":"review-a","thread_id":"thread-a","comment":{"id":"new","body":"Rep"}}"#;
    let req = r#"{"pr_url":"$U","pending_review_id":"review-a","expected_head_oid":"head-a","in_reply_to_thread_id":"thread-a","body":"Rep"}"#;
    let m = "AddPendingReviewComment";
    check(m, &reply, "thread-a", "other", ok, req);
    let sub = Pending::Submit {
        review: s("review-a"),
        commit: s("head-a"),
        event: Event::RequestChanges,
        body: s("Fix"),
    };
    let ok = r#"{"pr_url":"$U","event":"REQUEST_CHANGES","state":"CHANGES_REQUESTED","review":{"id":"review-a","state":"CHANGES_REQUESTED","commit_oid":"head-a"}}"#;
    let req = r#"{"pr_url":"$U","pending_review_id":"review-a","commit_oid":"head-a","event":"REQUEST_CHANGES","body":"Fix"}"#;
    let pat = r#""id":"review-a","state":"CHANGES_REQUESTED""#;
    let rep = r#""id":"review-a","state":"PENDING""#;
    check("SubmitPendingReview", &sub, pat, rep, ok, req);
}

#[test]
fn merge_queue_binds_receipts_to_membership_and_head() {
    let c = host_pr_core("GetMergeQueue EnqueuePullRequest DequeuePullRequest");
    let mq = |on: bool, h: &str| {
        format!(
            r#"{{"object":"session.github.merge_queue","pr_url":"$U","enabled":true,"queued":{on},"head_sha":"{h}","position":3,"state":"QUEUED"}}"#
        )
    };
    let (a, b, ok) = (mq(false, "head-a"), mq(true, "head-b"), mq(true, "head-a"));
    q(&c, "EnqueuePullRequest", &[&a, &b, &ok]);
    let set = |h| run(c.change_pull_request_queue("conv_a", URL, h));
    uncertain(set(Some("head-a")));
    uncertain(set(Some("head-a")));
    let queued = set(Some("head-a")).unwrap();
    assert!(queued.queued == Some(true) && queued.position == Some(3));
    q(&c, "DequeuePullRequest", &[&a]);
    assert_eq!(set(None).unwrap().position, None);
    let bad = r#"{"object":"session.github.merge_queue","pr_url":"$U","queued":"true"}"#;
    q(&c, "GetMergeQueue", &[&a, bad]);
    let get = || run(c.pull_request_merge_queue("conv_a", URL));
    assert_eq!(get().unwrap().state, None);
    malformed(get());
}

#[test]
fn published_actions_and_comment_rights_enforce_provider_receipts() {
    let extra = "EnableAutoMerge SetReviewThreadResolved EditComment DeleteComment AddReaction SubmitReviewVerdict";
    let c = host_pr_core(extra);
    let pub_ch = |ch: Pub<'_>| run(c.publish_pull_request_change("conv_a", URL, ch));
    let chk = |m: &str, ch: Pub<'_>, ok: &str| {
        q(&c, m, &[&ok.replace("$U", "other"), ok]);
        uncertain(pub_ch(ch));
        pub_ch(ch).unwrap();
    };
    let ok = r#"{"object":"session.github.pr_auto_merge_batch","results":[{"pr_url":"$U","enabled_at":"now"}]}"#;
    chk("EnableAutoMerge", Pub::AutoMerge(M::Squash, "abc"), ok);
    let ok = r#"{"object":"session.github.review_thread_resolution","pr_url":"$U","thread_id":"thread-a","resolved":true}"#;
    let res = Pub::Resolution("thread-a", true);
    chk("SetReviewThreadResolved", res, ok);
    let edit = Pub::Edit {
        inline: false,
        number: 7,
        original: "before",
        body: "after",
    };
    let ok =
        r#"{"object":"session.github.comment_edit","pr_url":"$U","comment_id":7,"body":"after"}"#;
    chk("EditComment", edit, ok);
    let body = c.transport().last_body();
    assert_eq!(body["expected_body_sha256"].as_str().unwrap().len(), 64);
    let ok = r#"{"object":"session.github.comment_deleted","pr_url":"$U","comment_id":7}"#;
    chk("DeleteComment", Pub::Delete(true, 7), ok);
    let ok = r#"{"object":"session.github.reaction","pr_url":"$U","comment_id":7,"content":"HEART","reacted":true}"#;
    chk("AddReaction", Pub::React(false, 7, "HEART", true), ok);
    let ok = r#"{"object":"session.github.pr_review","pr_url":"$U","review":{"id":"r2","state":"APPROVED","body":"","commit_oid":"abc"}}"#;
    let rev = Pub::Review(Event::Approve, "abc", "");
    chk("SubmitReviewVerdict", rev, ok);

    let e1 = r#"{"object":"session.github.pr_auto_merge_batch","results":[{"pr_url":"$U","error":"Refused","unconfirmed":false}]}"#;
    let e2 = e1.replace("false", "true");
    q(&c, "EnableAutoMerge", &[e1, &e2]);
    let am = Pub::AutoMerge(M::Merge, "abc");
    rejected(pub_ch(am), 422);
    uncertain(pub_ch(am));

    let raw = r#"{"database_id":7,"viewer_did_author":false,"can_delete":true,"can_update":true,"can_react":true,"reactions":[{"content":"HEART","count":2,"viewer_reacted":true}]}"#;
    let mut item = json_str(raw);
    let dec = |v: &Value| decode_comment(v.as_object().unwrap()).unwrap().publication;
    let first = dec(&item).unwrap();
    assert!(!first.can_delete && !first.can_edit && first.can_react);
    item["viewer_did_author"] = true.into();
    item["database_id"] = json!(1_u64 << 53);
    assert!(dec(&item).is_none());
}

#[test]
fn discovery_reviewer_search_completions_and_attachment_uploads_bind_to_pr() {
    let extra = "ListBranchPullRequests LookupPullRequest GetPullRequestListStats SearchReviewers SearchCompletions UploadAttachment";
    let c = host_pr_core(extra);
    let list = r#"{"object":"list","data":[{"url":"$U","number":7,"state":"OPEN","title":"Matching","is_draft":true},{"url":"https://example.org/r/7","number":7}],"has_more":false}"#;
    q(&c, "ListBranchPullRequests", &[list]);
    let f = run(c.branch_pull_requests("conv_a", "topic")).unwrap();
    assert!(f.has_more && f.items.len() == 1 && f.items[0].status == PullRequestStatus::Draft);

    let l1 = r#"{"object":"session.github.pull_request_lookup","url":"$U","number":7,"state":"OPEN","title":"Matching","is_draft":true}"#;
    let l2 = l1.replace("$U", "https://example.org/o/r/pull/8");
    q(&c, "LookupPullRequest", &[l1, &l2]);
    assert_eq!(run(c.lookup_pull_request("conv_a", URL)).unwrap().number, 7);
    assert!(run(c.lookup_pull_request("conv_a", URL)).is_err());

    let s1 = r#"{"object":"list","data":[{"url":"$U","additions":12,"deletions":3}]}"#;
    let s2 = r#"{"object":"list","data":[{"url":"https://example.org/o/r/pull/8","additions":1}]}"#;
    q(&c, "GetPullRequestListStats", &[s1, s2]);
    let stats = |us: &[String]| run(c.pull_request_list_stats("conv_a", us));
    let urls = [URL.to_owned()];
    assert_eq!(stats(&urls).unwrap()[0].additions, Some(12));
    assert!(stats(&urls).is_err());
    let mixed = [URL.to_owned(), "https://example.com/a/b/pull/2".into()];
    assert!(stats(&mixed).is_err());

    let revs = r#"{"object":"list","data":[{"login":"team-a","kind":"team","name":"Team A"}],"has_more":true}"#;
    q(&c, "SearchReviewers", &[revs]);
    let r = run(c.search_pull_request_reviewers("conv_a", URL, "team")).unwrap();
    assert!(r.has_more && r.items[0].login == "team-a");

    let c1 = r#"{"kind":"reference","pull_requests":[{"url":"$U","number":7,"title":"Notes","state":"OPEN"},{"url":"https://example.org/other/repo/pull/3","number":3,"state":"OPEN"}]}"#;
    let c2 =
        r#"{"kind":"mention","people":[{"login":"reader","name":"Reader"},{"login":"bad name"}]}"#;
    q(&c, "SearchCompletions", &[c1, c2]);
    let comp =
        |is_ref, query| run(c.pull_request_completions("conv_a", URL, is_ref, query)).unwrap();
    assert!(comp(true, "Notes")[0].insert == "#7" && comp(false, "read")[0].insert == "@reader");

    let a1 = r#"{"object":"session.github.pr_attachment","url":"https://example.com/user-attachments/assets/a1","name":"picture.png","content_type":"image/png"}"#;
    let a2 = r#"{"object":"session.github.pr_attachment","url":"https://example.org/user-attachments/assets/ac-dc","name":"picture.png","content_type":"image/png"}"#;
    q(&c, "UploadAttachment", &[a1, a2]);
    let (nm, ct) = ("picture.png", "image/png");
    let up = || run(c.upload_pull_request_attachment("conv_a", URL, nm, ct, b"abc", "boundary"));
    uncertain(up());
    let asset = "https://example.org/user-attachments/assets/ac-dc";
    assert_eq!(up().unwrap().url, asset);
    let want = json!({"pr_url": URL, "name": nm, "content": "YWJj"});
    assert_eq!(c.transport().last_body(), want);
}
