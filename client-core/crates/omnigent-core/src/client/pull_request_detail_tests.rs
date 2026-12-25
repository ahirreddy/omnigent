//! A pull request's live detail and the changes the panel makes to it.

#![allow(clippy::too_many_lines, reason = "consolidated test cases")]
use super::SessionError as E;
use super::pull_request_detail::{
    CheckBucket, HOST_OFFLINE, PullRequestAvailability as Av, PullRequestCondition as C,
    PullRequestDetail, PullRequestInfo, ReviewState as RS, ReviewerKind as RK,
};
use super::pull_request_edits::{MergeMethod as M, ReviewerTarget};
use super::pull_requests::PullRequestStatus;
use super::test_support::{RouteTransport, connected, json_str, query_value, run, still_pending};
use crate::testing::{asserts, chk, eqs, for_cases};
use serde_json::json;
const INFO: &str = "/v1/sessions/conv_a/resources/github";
const PR: &str = "https://github.com/o/r/pull/7";
const READY: &str = r##"{"available":true,"branch":"fix","repo":{"name_with_owner":"o/r"},"selected_pr_url":"https://github.com/o/r/pull/7","provider":"github","provider_display":{"display_name":"GitHub","number_prefix":"#"},"auth":{"authenticated":true},"capabilities":{"label_editing":true,"merging":true,"comment_posting":false},"tracking_available":true,"warnings":["slow"],"discovery_warnings":["gitlab down"],"prs":[{"url":"https://github.com/o/r/pull/7","host":"github.com","repository":"o/r","number":7,"title":"Fix","relationship":"created","state":"OPEN"}],"pr":{"number":7,"title":"Fix","state":"OPEN","url":"https://github.com/o/r/pull/7","is_draft":false,"head_sha":"abc","checks":{"passing":2,"failing":0,"pending":0,"total":2,"runs":[{"name":"lint","bucket":"passing"},{"name":"x","bucket":"odd"}]},"comments":[{"author":"bob","body":"LGTM"}],"reviewers":[{"login":"core","kind":"team","state":"PENDING"},{"login":"bob","kind":"user","state":"APPROVED"}],"labels":[{"name":"bug","color":"d73a4a"}],"merge_state_status":"CLEAN","auto_merge":null}}"##;
fn info(body: &str) -> PullRequestInfo {
    PullRequestInfo::from_value(&json_str(body)).unwrap()
}

#[test]
fn info_conditions_and_availability_mapping() {
    let detail = info(READY);
    let pr = detail.pull_request.unwrap();
    let revs = pr.reviewers.unwrap();
    let mut payload = json_str(READY);
    (
        payload["workspace_repo"],
        payload["prs"][0]["provider"],
        payload["prs"][0]["provider_display"],
    ) = (
        json!({"host": "example.com"}),
        "other".into(),
        json!({"id": "github", "number_prefix": "#"}),
    );
    let mapped = PullRequestInfo::from_value(&payload).unwrap();
    let (zero, failing, pending) = (
        r#"{"failing":0,"pending":0}"#,
        r#"{"failing":1}"#,
        r#"{"pending":1}"#,
    );
    for_cases! { (st, draft, c, mg, want) in {
        ("MERGED", false, zero, "null", C::Merged); ("OPEN", false, zero, r#""DIRTY""#, C::Conflict);
        ("OPEN", true, failing, "null", C::ChecksFailing); ("OPEN", true, pending, "null", C::Draft);
        ("OPEN", false, pending, r#""CLEAN""#, C::ChecksRunning); ("OPEN", false, zero, r#""BLOCKED""#, C::Open);
    } {
        let raw = format!(r#"{{"number":1,"title":"t","url":"u","state":"{st}","is_draft":{draft},"checks":{c},"merge_state_status":{mg}}}"#);
        assert_eq!(PullRequestDetail::from_value(&json_str(&raw)).unwrap().condition, want);
    }}
    asserts! {
        detail.tracking_available; detail.capabilities.merging; !detail.capabilities.comment_posting;
        detail.linked[0].hash_references; detail.workspace_host.is_none(); !mapped.linked[0].hash_references;
        C::Conflict.priority() < C::Ready.priority(); C::Ready.priority() < C::Closed.priority();
    }
    chk! {
        info(r#"{"available":true,"auth":{"authenticated":false,"cli":{"name":"gh","available":false}}}"#).availability => Av::NoCli { cli } if cli == "gh";
        info(r#"{"available":true,"auth":{"authenticated":false,"hint":"Run gh auth login"}}"#).availability => Av::RepositoryUnresolved { hint } if hint.as_deref() == Some("Run gh auth login");
    }
    eqs! {
        (detail.availability, detail.warnings, pr.condition, pr.checks.runs.len(), pr.checks.runs[0].bucket) => (Av::Ready, vec!["slow".into(), "gitlab down".into()], C::Ready, 1, CheckBucket::Passing);
        (revs[0].kind, revs[1].state, mapped.workspace_host.as_deref(), C::of_stored(PullRequestStatus::Draft)) => (RK::Team, RS::Approved, Some("example.com"), C::Draft);
        (info(r#"{"available":false,"reason":"not_a_git_repo"}"#).availability, info(r#"{"available":true,"repo":{"name_with_owner":"o/r"},"branch":"b"}"#).availability) => (Av::NotAGitRepository, Av::NoPullRequest);
    }
}

#[test]
fn info_reads_and_disconnect_contracts() {
    let tr = RouteTransport::local();
    tr.queue(
        "GET",
        INFO,
        [
            (200, READY),
            (
                404,
                r#"{"error":{"message":"Resource 'github' not found"}}"#,
            ),
            (
                404,
                r#"{"detail":"Session has no filesystem; GitHub API unavailable."}"#,
            ),
            (
                503,
                r#"{"error":{"code":"runner_unavailable","message":"x"}}"#,
            ),
            (401, r#"{"detail":"expired"}"#),
        ],
    );
    let core = connected(tr);
    let read = || run(core.pull_request_info("conv_a", Some(PR)));
    for want in [Av::Ready, Av::HostOutdated, Av::Unavailable] {
        assert_eq!(read().unwrap().availability, want);
    }
    let (r503, r401) = (read(), read());
    let first = core
        .transport()
        .taken()
        .into_iter()
        .find(|r| r.url.contains(INFO))
        .unwrap();
    let gated = RouteTransport::local();
    gated.ok(INFO, READY);
    let gate = gated.gate("GET", INFO);
    let gated_core = connected(gated);
    let mut pending = std::pin::pin!(gated_core.pull_request_info("conv_a", None));
    assert!(still_pending(pending.as_mut()));
    gated_core.disconnect();
    gate.open();
    assert!(!core.is_connected());
    chk! { r503 => Err(E::HostOffline { message }) if message == HOST_OFFLINE; r401 => Err(E::Unauthorized { .. }); }
    eqs! { (query_value(&first, "pr_url").as_deref(), run(pending)) => (Some(PR), Err(E::NotConnected)); }
}

#[test]
fn patch_and_edits_wire_contracts() {
    let tr = RouteTransport::local();
    let route = |s: &str| format!("{INFO}/{s}");
    tr.queue_ok(
        "GET",
        &route("diff"),
        [
            r#"{"patch":"diff --git a/x b/x\n"}"#,
            r#"{"patch":"","unavailable_reason":"pr_outside_workspace"}"#,
        ],
    );
    tr.on_ok("POST", &route("prs"), READY)
        .on_ok(
            "POST",
            &route("labels"),
            r#"{"labels":[{"name":"bug","color":"d73a4a"}]}"#,
        )
        .on_ok(
            "GET",
            &route("labels"),
            r#"{"data":[{"name":"a"}],"has_more":true}"#,
        )
        .on_ok(
            "GET",
            &route("reviewers"),
            r#"{"data":[{"login":"core","kind":"team"}]}"#,
        )
        .on_ok(
            "POST",
            &route("reviewers"),
            r#"{"reviewers":[{"login":"core","kind":"team","state":"PENDING"}]}"#,
        )
        .on_ok(
            "GET",
            &route("merge-options"),
            r#"{"methods":["squash","octopus"],"default":"squash"}"#,
        )
        .on_ok("POST", &route("merge"), "{}")
        .on_ok(
            "POST",
            &route("comments"),
            r#"{"comment":{"author":"me","body":"hi"}}"#,
        )
        .on(
            "POST",
            &route("disable-auto-merge"),
            400,
            r#"{"detail":"cannot disable auto-merge"}"#,
        );
    let core = connected(tr);
    let (p1, p2) = (
        run(core.pull_request_patch("conv_a", Some(PR), None)).unwrap(),
        run(core.pull_request_patch("conv_a", Some(PR), None)).unwrap(),
    );
    let linked = run(core.link_pull_request("conv_a", &format!(" {PR} ")))
        .unwrap()
        .selected_url;
    run(core.unlink_pull_request("conv_a", PR)).unwrap();
    let lbl = run(core.update_pull_request_labels("conv_a", PR, &["bug".into()], &[])).unwrap();
    let repo_lbls = run(core.pull_request_repository_labels("conv_a", PR)).unwrap();
    let cand = run(core.pull_request_review_candidates("conv_a", PR)).unwrap();
    let revs = run(core.update_pull_request_reviewers(
        "conv_a",
        PR,
        &[ReviewerTarget {
            login: "core".into(),
            kind: RK::Team,
        }],
        &[],
    ))
    .unwrap();
    let opts = run(core.pull_request_merge_options("conv_a", PR)).unwrap();
    run(core.merge_pull_request("conv_a", PR, M::Squash, "abc")).unwrap();
    let cmt = run(core.post_pull_request_comment("conv_a", PR, "hi")).unwrap();
    let dis = run(core.disable_pull_request_auto_merge("conv_a", PR));
    let bodies = core.transport().write_bodies();
    asserts! { p1.patch.starts_with("diff --git"); p2.unavailable.unwrap().contains("outside"); repo_lbls.has_more; }
    chk! {
        dis => Err(E::Rejected { status: 400, message }) if message == "cannot disable auto-merge";
        run(core.merge_pull_request("conv_a", PR, M::Merge, "")) => Err(E::InvalidInput { .. });
    }
    eqs! {
        (linked.as_deref(), lbl[0].name.as_str(), cand.items[0].kind, revs[0].state) => (Some(PR), "bug", RK::Team, RS::Pending);
        (opts.methods, opts.default_method, cmt.author.as_deref()) => (vec![M::Squash], Some(M::Squash), Some("me"));
        (bodies[0].clone(), bodies[4].clone()) => (json!({"url": PR, "action": "attach"}), json!({"pr_url": PR, "merge_method": "squash", "expected_head": "abc"}));
    }
}
