//! The session's feature- and capability-gated pull request route.

#![allow(clippy::too_many_lines, reason = "consolidated test cases")]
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
use crate::testing::{asserts, chk, eqs};
use serde_json::{Value, json};
type Core = ClientCore<RouteTransport>;
const PREFIX: &str =
    "/v1/sessions/conv_a/workspace/omnigent.api.workspace.v1alpha1.WorkspaceService/";
const LEGACY: &str = "/v1/sessions/conv_a/resources/github";
const ENABLED: &str = r#"{"features":{"pull_requests_v2":true,"workspace_sidebar_v2":true,"workspace_api_server_access":true}}"#;
const READS: &str = "GetPullRequest ListPullRequestFiles GetPullRequestDiff ListPullRequestCommits ListReviewThreads ListReviewThreadComments";
const URL: &str = "https://example.org/o/r/pull/7";
const ATT: &str = "https://github.com/user-attachments/assets/12345678-aaaa-bbbb-cccc-123456789abc";
fn caps(list: &str) -> String {
    json!({"capabilities": list.split_whitespace().collect::<Vec<_>>()}).to_string()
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
    let bodies = items
        .iter()
        .map(|p| format!(r#"{{"payload":{}}}"#, p.replace("$U", URL)));
    c.transport()
        .queue_ok("POST", &format!("{PREFIX}{method}"), bodies);
}
fn stream(mime: &str, end: &Value) -> Reply {
    let meta = json!({"metadata":{"contentType":mime,"size":"3"},"data":"AQI="});
    Reply::Typed {
        status: 200,
        content_type: "application/connect+json".into(),
        body: [
            frame(0, &meta),
            frame(0, &json!({"data":"Aw=="})),
            frame(2, end),
        ]
        .concat(),
    }
}

#[test]
fn pr_image_streaming_and_host_gating() {
    let c = connected(RouteTransport::local());
    let t = c.transport();
    let pr = "https://github.com/o/r/pull/7/files?view=unified#discussion";
    let read = |p: &str, img: &str| run(c.read_pull_request_image("conv_a", p, img));
    asserts! { read("https://github.com/o/r/pull/7", &ATT.replace("github.com", "example.com")).is_err(); read(URL, ATT).is_err(); }
    let m = "ReadPullRequestImage";
    t.ok("/v1/info", ENABLED).queue_ok(
        "POST",
        &format!("{PREFIX}GetCapabilities"),
        [caps(READS), caps(&format!("{READS} {m}"))],
    );
    run(c.panel_features()).unwrap();
    chk! { read(pr, ATT) => Err(E::Rejected { status: 501, .. }); }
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
    let img_ok = read(pr, &ATT.to_uppercase()).unwrap();
    asserts! { read(pr, ATT).is_err(); read(pr, ATT).is_err(); }
    let call = t.taken().into_iter().find(|r| r.url.ends_with(m)).unwrap();
    let body = call.body.as_deref().unwrap();
    let c2 = host_pr_core("ComparePullRequestRange");
    q(&c2, "GetPullRequest", &[r#"{"available":false}"#]);
    q(&c2, "GetPullRequestDiff", &["null", r#"{"patch":"ok"}"#]);
    let info_ok = run(c2.pull_request_info("conv_a", Some(URL))).is_ok();
    let at =
        |s: &str, segs: &[&str]| run(c2.host_resource_read_at(&format!("{LEGACY}/{s}"), segs, &[]));
    let (r_lab, r_bad_diff, r_ok_diff) = (
        at("labels", &[]),
        at("diff", &["src", "lib.rs"]),
        at("diff", &["src", "lib.rs"]).unwrap(),
    );
    let (head, base) = ("a".repeat(40), "b".repeat(40));
    q(
        &c2,
        "ComparePullRequestRange",
        &[
            &format!(r#"{{"patch":"","head_sha":"{base}"}}"#),
            &format!(r#"{{"patch":"","head_sha":"{head}","pr_url":"$U"}}"#),
        ],
    );
    let (cmp_bad, cmp_ok) = (
        run(c2.pull_request_compare_diff("conv_a", URL, &base, &head)),
        run(c2.pull_request_compare_diff("conv_a", URL, &base, &head))
            .unwrap()
            .patch,
    );
    let calls = c2.transport().taken();
    let hdr = HttpHeader::new("Connect-Protocol-Version", "1");
    asserts! {
        info_ok;
        calls.iter().filter(|r| r.url.contains(PREFIX)).all(|r| r.headers.contains(&hdr));
        !calls.iter().any(|r| r.url.contains(LEGACY));
    }
    chk! { r_lab => Err(E::Rejected { status: 501, .. }); r_bad_diff => Err(E::MalformedResponse { .. }); cmp_bad => Err(E::MalformedResponse { .. }); }
    eqs! {
        (img_ok, body[0], serde_json::from_slice::<Value>(&body[5..]).unwrap()) => (vec![1, 2, 3], 0, json!({"pr_url": "https://github.com/o/r/pull/7", "image_url": ATT}));
        (r_ok_diff, cmp_ok.as_str()) => (json!({"patch": "ok"}), "");
    }
}

#[test]
fn host_writes_pending_review_and_merge_queue() {
    let c = host_pr_core("MergePullRequestAsAccount SetPullRequestState SetPullRequestDraft");
    q(
        &c,
        "MergePullRequestAsAccount",
        &["{}", r#"{"pr_url":"$U"}"#],
    );
    let merge = || run(c.merge_pull_request_as("conv_a", URL, M::Squash, "head-a", Some("rev")));
    let (m_unc, m_ok, m_rej) = (
        merge(),
        merge(),
        run(c.merge_pull_request("conv_a", URL, M::Squash, "head-a")),
    );
    let ok_s = r#"{"object":"session.github.pr_state","pr_url":"$U","state":"CLOSED"}"#;
    q(
        &c,
        "SetPullRequestState",
        &[&ok_s.replace("$U", "other"), ok_s],
    );
    let (l_unc, ()) = (
        run(c.change_pull_request_lifecycle("conv_a", URL, Life::Close)),
        run(c.change_pull_request_lifecycle("conv_a", URL, Life::Close)).unwrap(),
    );
    let cp = host_pr_core(
        "GetPendingReview AddPendingReviewComment UpdatePendingReviewComment SubmitPendingReview",
    );
    let d = r#"{"id":"draft-a","body":"Earlier","can_update":true,"can_delete":true}"#;
    let p1 = format!(
        r#"{{"object":"session.github.pr_pending_review","head_sha":"head-a","review":{{"id":"review-a","body":"","commit_oid":"head-a","read_count":1,"comment_count":2}},"threads":[{{"path":"notes.md","line":3,"comments":{{"data":[{d}]}}}}],"unplaced":[],"complete":false}}"#
    );
    q(
        &cp,
        "GetPendingReview",
        &[
            &p1,
            &p1.replace(r#""complete":false"#, r#""complete":true"#),
        ],
    );
    let (rec, p_bad) = (
        run(cp.pending_pull_request_review("conv_a", URL)).unwrap(),
        run(cp.pending_pull_request_review("conv_a", URL)),
    );
    let apply = |ch: &Pending| run(cp.change_pending_pull_request_review("conv_a", URL, ch));
    let p_rej = apply(&Pending::Start {
        commit: "head-a".into(),
    });
    let sub = Pending::Submit {
        review: "review-a".into(),
        commit: "head-a".into(),
        event: Event::RequestChanges,
        body: "Fix".into(),
    };
    let ok_r = r#"{"pr_url":"$U","event":"REQUEST_CHANGES","state":"CHANGES_REQUESTED","review":{"id":"review-a","state":"CHANGES_REQUESTED","commit_oid":"head-a"}}"#;
    q(
        &cp,
        "SubmitPendingReview",
        &[&ok_r.replace("CHANGES_REQUESTED", "PENDING"), ok_r],
    );
    let (s_unc, _) = (apply(&sub), apply(&sub).unwrap());
    let cq = host_pr_core("GetMergeQueue EnqueuePullRequest DequeuePullRequest");
    let mq = |on: bool, h: &str| {
        format!(
            r#"{{"object":"session.github.merge_queue","pr_url":"$U","enabled":true,"queued":{on},"head_sha":"{h}","position":3,"state":"QUEUED"}}"#
        )
    };
    let (a, ok_q) = (mq(false, "head-a"), mq(true, "head-a"));
    q(&cq, "EnqueuePullRequest", &[&a, &mq(true, "head-b"), &ok_q]);
    let set = |h| run(cq.change_pull_request_queue("conv_a", URL, h));
    let (q1, q2, q3) = (
        set(Some("head-a")),
        set(Some("head-a")),
        set(Some("head-a")).unwrap().position,
    );
    q(&cq, "DequeuePullRequest", &[&a]);
    let q4 = set(None).unwrap().position;
    q(
        &cq,
        "GetMergeQueue",
        &[r#"{"object":"session.github.merge_queue","pr_url":"$U","queued":"true"}"#],
    );
    let q_bad = run(cq.pull_request_merge_queue("conv_a", URL));
    asserts! { !rec.complete; }
    chk! {
        m_unc => Err(E::DeliveryUncertain { .. }); m_rej => Err(E::Rejected { status: 501, .. });
        l_unc => Err(E::DeliveryUncertain { .. }); p_bad => Err(E::MalformedResponse { .. });
        p_rej => Err(E::Rejected { status: 501, .. }); s_unc => Err(E::DeliveryUncertain { .. });
        q1 => Err(E::DeliveryUncertain { .. }); q2 => Err(E::DeliveryUncertain { .. }); q_bad => Err(E::MalformedResponse { .. });
    }
    eqs! { (m_ok, rec.drafts[0].path.as_deref(), q3, q4) => (Ok(()), Some("notes.md"), Some(3), None); }
}

#[test]
fn published_actions_comment_rights_and_discovery() {
    let c = host_pr_core(
        "EnableAutoMerge SetReviewThreadResolved EditComment DeleteComment AddReaction SubmitReviewVerdict",
    );
    let pub_ch = |ch: Pub<'_>| run(c.publish_pull_request_change("conv_a", URL, ch));
    let check = |m: &str, ch: Pub<'_>, ok: &str| {
        q(&c, m, &[&ok.replace("$U", "other"), ok]);
        chk! { pub_ch(ch) => Err(E::DeliveryUncertain { .. }); }
        pub_ch(ch).unwrap();
    };
    check(
        "EnableAutoMerge",
        Pub::AutoMerge(M::Squash, "abc"),
        r#"{"object":"session.github.pr_auto_merge_batch","results":[{"pr_url":"$U","enabled_at":"now"}]}"#,
    );
    check(
        "SetReviewThreadResolved",
        Pub::Resolution("t", true),
        r#"{"object":"session.github.review_thread_resolution","pr_url":"$U","thread_id":"t","resolved":true}"#,
    );
    check(
        "EditComment",
        Pub::Edit {
            inline: false,
            number: 7,
            original: "a",
            body: "b",
        },
        r#"{"object":"session.github.comment_edit","pr_url":"$U","comment_id":7,"body":"b"}"#,
    );
    check(
        "DeleteComment",
        Pub::Delete(true, 7),
        r#"{"object":"session.github.comment_deleted","pr_url":"$U","comment_id":7}"#,
    );
    check(
        "AddReaction",
        Pub::React(false, 7, "HEART", true),
        r#"{"object":"session.github.reaction","pr_url":"$U","comment_id":7,"content":"HEART","reacted":true}"#,
    );
    check(
        "SubmitReviewVerdict",
        Pub::Review(Event::Approve, "abc", ""),
        r#"{"object":"session.github.pr_review","pr_url":"$U","review":{"id":"r2","state":"APPROVED","body":"","commit_oid":"abc"}}"#,
    );
    let e1 = r#"{"object":"session.github.pr_auto_merge_batch","results":[{"pr_url":"$U","error":"No","unconfirmed":false}]}"#;
    q(&c, "EnableAutoMerge", &[e1, &e1.replace("false", "true")]);
    let (e_rej, e_unc) = (
        pub_ch(Pub::AutoMerge(M::Merge, "abc")),
        pub_ch(Pub::AutoMerge(M::Merge, "abc")),
    );
    let mut item = json_str(
        r#"{"database_id":7,"viewer_did_author":false,"can_delete":true,"can_update":true,"can_react":true,"reactions":[]}"#,
    );
    let first = decode_comment(item.as_object().unwrap())
        .unwrap()
        .publication
        .unwrap();
    item["viewer_did_author"] = true.into();
    item["database_id"] = json!(1_u64 << 53);
    let cd = host_pr_core(
        "ListBranchPullRequests LookupPullRequest GetPullRequestListStats SearchReviewers SearchCompletions UploadAttachment",
    );
    q(
        &cd,
        "ListBranchPullRequests",
        &[
            r#"{"object":"list","data":[{"url":"$U","number":7,"state":"OPEN","title":"M","is_draft":true},{"url":"https://example.org/r/7","number":7}],"has_more":false}"#,
        ],
    );
    let f = run(cd.branch_pull_requests("conv_a", "topic")).unwrap();
    let l1 = r#"{"object":"session.github.pull_request_lookup","url":"$U","number":7,"state":"OPEN","title":"M","is_draft":true}"#;
    q(
        &cd,
        "LookupPullRequest",
        &[l1, &l1.replace("$U", "https://example.org/o/r/pull/8")],
    );
    let (lk1, lk2) = (
        run(cd.lookup_pull_request("conv_a", URL)).unwrap().number,
        run(cd.lookup_pull_request("conv_a", URL)),
    );
    q(
        &cd,
        "GetPullRequestListStats",
        &[r#"{"object":"list","data":[{"url":"$U","additions":12,"deletions":3}]}"#],
    );
    q(
        &cd,
        "SearchReviewers",
        &[
            r#"{"object":"list","data":[{"login":"team-a","kind":"team","name":"Team A"}],"has_more":true}"#,
        ],
    );
    q(
        &cd,
        "SearchCompletions",
        &[
            r#"{"kind":"reference","pull_requests":[{"url":"$U","number":7,"title":"Notes","state":"OPEN"}]}"#,
            r#"{"kind":"mention","people":[{"login":"reader","name":"Reader"},{"login":"bad name"}]}"#,
        ],
    );
    q(
        &cd,
        "UploadAttachment",
        &[
            r#"{"object":"session.github.pr_attachment","url":"https://example.com/user-attachments/assets/a1","name":"p.png","content_type":"image/png"}"#,
            r#"{"object":"session.github.pr_attachment","url":"https://example.com/user-attachments/assets/ac-dc","name":"p.png","content_type":"image/png"}"#,
        ],
    );
    let up =
        || run(cd.upload_pull_request_attachment("conv_a", URL, "p.png", "image/png", b"abc", "b"));
    let (u1, u2) = (up(), up().unwrap().url);
    asserts! { !first.can_delete; !first.can_edit; first.can_react; decode_comment(item.as_object().unwrap()).unwrap().publication.is_none(); f.has_more; lk2.is_err(); }
    chk! { e_rej => Err(E::Rejected { status: 422, .. }); e_unc => Err(E::DeliveryUncertain { .. }); u1 => Err(E::DeliveryUncertain { .. }); }
    eqs! {
        (f.items.len(), f.items[0].status, lk1) => (1, PullRequestStatus::Draft, 7);
        run(cd.pull_request_list_stats("conv_a", &[URL.to_owned()])).unwrap()[0].additions => Some(12);
        run(cd.search_pull_request_reviewers("conv_a", URL, "team")).unwrap().items[0].login => "team-a";
        (run(cd.pull_request_completions("conv_a", URL, true, "Notes")).unwrap()[0].insert.as_str(), run(cd.pull_request_completions("conv_a", URL, false, "read")).unwrap()[0].insert.as_str()) => ("#7", "@reader");
        u2 => "https://example.com/user-attachments/assets/ac-dc";
    }
}
