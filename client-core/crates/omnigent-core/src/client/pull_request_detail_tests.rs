//! A pull request's live detail and the changes the panel makes to it.

use serde_json::json;

use super::SessionError as E;
use super::pull_request_detail::{
    CheckBucket, HOST_OFFLINE, PullRequestAvailability as Av, PullRequestCondition as C,
    PullRequestDetail, PullRequestInfo, ReviewState as RS, ReviewerKind as RK,
};
use super::pull_request_edits::{MergeMethod as M, ReviewerTarget};
use super::pull_requests::PullRequestStatus;
use super::test_support::{RouteTransport, connected, json_str, query_value, run, still_pending};

const INFO: &str = "/v1/sessions/conv_a/resources/github";
const PR: &str = "https://github.com/o/r/pull/7";
const READY: &str = r##"{"available":true,"branch":"fix","repo":{"name_with_owner":"o/r"},"selected_pr_url":"https://github.com/o/r/pull/7","provider":"github","provider_display":{"display_name":"GitHub","number_prefix":"#"},"auth":{"authenticated":true},"capabilities":{"label_editing":true,"merging":true,"comment_posting":false},"tracking_available":true,"warnings":["slow"],"discovery_warnings":["gitlab down"],"prs":[{"url":"https://github.com/o/r/pull/7","host":"github.com","repository":"o/r","number":7,"title":"Fix","relationship":"created","state":"OPEN"}],"pr":{"number":7,"title":"Fix","state":"OPEN","url":"https://github.com/o/r/pull/7","is_draft":false,"head_sha":"abc","checks":{"passing":2,"failing":0,"pending":0,"total":2,"runs":[{"name":"lint","bucket":"passing"},{"name":"x","bucket":"odd"}]},"comments":[{"author":"bob","body":"LGTM"}],"reviewers":[{"login":"core","kind":"team","state":"PENDING"},{"login":"bob","kind":"user","state":"APPROVED"}],"labels":[{"name":"bug","color":"d73a4a"}],"merge_state_status":"CLEAN","auto_merge":null}}"##;

fn err<T>(r: Result<T, E>) -> E {
    r.err().unwrap()
}

fn info(body: &str) -> PullRequestInfo {
    PullRequestInfo::from_value(&json_str(body)).unwrap()
}

fn edit_routes() -> RouteTransport {
    let t = RouteTransport::local();
    let p = |s: &str| format!("{INFO}/{s}");
    let lbls = r#"{"labels":[{"name":"bug","color":"d73a4a"}]}"#;
    let r_lbls = r#"{"data":[{"name":"a"},{"name":"b"}],"has_more":true}"#;
    let cands = r#"{"data":[{"login":"ann","kind":"user"},{"login":"core","kind":"team"}]}"#;
    let revs = r#"{"reviewers":[{"login":"core","kind":"team","state":"PENDING"}]}"#;
    let opts = r#"{"methods":["squash","merge","octopus"],"default":"squash"}"#;
    let cmt = r#"{"comment":{"author":"me","body":"hi"}}"#;
    let no_am = r#"{"detail":"cannot disable auto-merge"}"#;
    t.on_ok("POST", &p("prs"), READY);
    t.on_ok("POST", &p("labels"), lbls);
    t.on_ok("GET", &p("labels"), r_lbls);
    t.on_ok("GET", &p("reviewers"), cands);
    t.on_ok("POST", &p("reviewers"), revs);
    t.on_ok("GET", &p("merge-options"), opts);
    t.on_ok("POST", &p("merge"), "{}");
    t.on_ok("POST", &p("comments"), cmt);
    t.on("POST", &p("disable-auto-merge"), 400, no_am);
    t
}

#[test]
fn info_decodes_detail_capabilities_and_provider_references() {
    let d = info(READY);
    assert!(d.availability == Av::Ready && d.warnings == ["slow", "gitlab down"]);
    assert!(d.provider_name.as_deref() == Some("GitHub") && d.repository.as_deref() == Some("o/r"));
    assert!(d.tracking_available && d.capabilities.merging && !d.capabilities.comment_posting);
    assert!(d.linked[0].hash_references && d.workspace_host.is_none());
    let pr = d.pull_request.unwrap();
    assert!(pr.condition == C::Ready && pr.checks.runs.len() == 1);
    assert_eq!(pr.checks.runs[0].bucket, CheckBucket::Passing);
    assert_eq!(pr.comments[0].author.as_deref(), Some("bob"));
    let revs = pr.reviewers.unwrap();
    assert!(revs[0].kind == RK::Team && revs[1].state == RS::Approved);
    assert_eq!(pr.labels.unwrap()[0].color.as_deref(), Some("d73a4a"));
    assert!(pr.reports_merge_state && pr.auto_merge.is_none());
    let mut payload = json_str(READY);
    payload["workspace_repo"] = json!({"host": "example.com"});
    payload["prs"][0]["provider"] = "other".into();
    payload["prs"][0]["provider_display"] = json!({"id": "github", "number_prefix": "#"});
    let m = PullRequestInfo::from_value(&payload).unwrap();
    assert!(m.workspace_host.as_deref() == Some("example.com") && !m.linked[0].hash_references);
    payload["prs"][0]["provider_display"]["id"] = "other".into();
    assert!(PullRequestInfo::from_value(&payload).unwrap().linked[0].hash_references);
}

#[test]
fn condition_precedence_priority_and_stored_mapping() {
    let (z, f, p, pt) = (
        r#"{"failing":0,"pending":0}"#,
        r#"{"failing":1}"#,
        r#"{"pending":1}"#,
        r#"{"partial":true}"#,
    );
    let chk = |st, draft, chk, mg, want| {
        let raw = format!(
            r#"{{"number":1,"title":"t","url":"u","state":"{st}","is_draft":{draft},"checks":{chk},"merge_state_status":{mg}}}"#
        );
        assert_eq!(
            PullRequestDetail::from_value(&json_str(&raw))
                .unwrap()
                .condition,
            want
        );
    };
    chk("MERGED", false, z, "null", C::Merged);
    chk("CLOSED", false, z, "null", C::Closed);
    chk("OPEN", false, z, r#""DIRTY""#, C::Conflict);
    chk("OPEN", true, f, "null", C::ChecksFailing);
    chk("OPEN", true, p, "null", C::Draft);
    chk("OPEN", false, p, r#""CLEAN""#, C::ChecksRunning);
    chk("OPEN", false, pt, r#""CLEAN""#, C::Open);
    chk("OPEN", false, z, r#""BLOCKED""#, C::Open);
    let p1 = [
        C::Conflict,
        C::ChecksFailing,
        C::Ready,
        C::ChecksRunning,
        C::Open,
    ];
    let p2 = [C::Draft, C::Unknown, C::Merged, C::Closed];
    assert_eq!(p1.map(C::priority), [0, 1, 2, 3, 4]);
    assert_eq!(p2.map(C::priority), [5, 6, 7, 8]);
    assert_eq!(C::of_stored(PullRequestStatus::Draft), C::Draft);
    let raw = r#"{"number":1,"url":"u","title":"t","state":"ODD","auto_merge":{"merge_method":"SQUASH"}}"#;
    let odd = PullRequestDetail::from_value(&json_str(raw)).unwrap();
    let method = odd.auto_merge.unwrap().merge_method;
    assert!(odd.condition == C::Unknown && method.as_deref() == Some("SQUASH"));
}

#[test]
fn availability_maps_repo_auth_and_fallback_reasons() {
    let av = |s| info(s).availability;
    assert_eq!(
        av(r#"{"available":false,"reason":"not_a_git_repo"}"#),
        Av::NotAGitRepository
    );
    let r = av(r#"{"available":false,"reason":"unsupported_remote","remote_host":"git.x"}"#);
    assert!(
        matches!(r, Av::UnsupportedRemote { remote_host } if remote_host.as_deref() == Some("git.x"))
    );
    let r = av(
        r#"{"available":true,"auth":{"authenticated":false,"cli":{"name":"gh","available":false}}}"#,
    );
    assert!(matches!(r, Av::NoCli { cli } if cli == "gh"));
    let r = av(r#"{"available":true,"auth":{"authenticated":false,"hint":"Run gh auth login"}}"#);
    assert!(
        matches!(r, Av::RepositoryUnresolved { hint } if hint.as_deref() == Some("Run gh auth login"))
    );
    let no_pr = av(r#"{"available":true,"repo":{"name_with_owner":"o/r"},"branch":"b"}"#);
    let unav =
        av(r#"{"available":true,"repo":{"name_with_owner":"o/r"},"warnings":["rate limited"]}"#);
    assert!(no_pr == Av::NoPullRequest && unav == Av::Unavailable);
}

#[test]
fn info_reads_selected_pr_maps_failures_and_honors_disconnect() {
    let t = RouteTransport::local();
    let e1 = r#"{"error":{"message":"Resource 'github' not found"}}"#;
    let e2 = r#"{"detail":"Session has no filesystem; GitHub API unavailable."}"#;
    let e3 = r#"{"error":{"code":"runner_unavailable","message":"x"}}"#;
    let e4 = r#"{"detail":"PR not associated"}"#;
    let e5 = r#"{"detail":"expired"}"#;
    let rep = [
        (200, READY),
        (404, e1),
        (404, e2),
        (503, e3),
        (400, e4),
        (401, e5),
    ];
    t.queue("GET", INFO, rep);
    let c = connected(t);
    let read = || run(c.pull_request_info("conv_a", Some(PR)));
    for want in [Av::Ready, Av::HostOutdated, Av::Unavailable] {
        assert_eq!(read().unwrap().availability, want);
    }
    assert!(matches!(err(read()), E::HostOffline { message } if message == HOST_OFFLINE));
    assert!(
        matches!(err(read()), E::Rejected { status: 400, message } if message == "PR not associated")
    );
    assert!(matches!(err(read()), E::Unauthorized { .. }) && !c.is_connected());
    let taken = c.transport().taken();
    let first = taken.iter().find(|r| r.url.contains(INFO)).unwrap();
    assert_eq!(query_value(first, "pr_url").as_deref(), Some(PR));
    assert!(matches!(
        err(run(c.pull_request_info("../x", None))),
        E::InvalidIdentifier { .. }
    ));
    let gated = RouteTransport::local();
    gated.ok(INFO, READY);
    let gate = gated.gate("GET", INFO);
    let c = connected(gated);
    let mut pending = std::pin::pin!(c.pull_request_info("conv_a", None));
    assert!(still_pending(pending.as_mut()));
    c.disconnect();
    gate.open();
    assert_eq!(run(pending), Err(E::NotConnected));
}

#[test]
fn patch_reads_diff_and_unavailable_reasons() {
    let transport = RouteTransport::local();
    let ok_patch = r#"{"patch":"diff --git a/x b/x\n"}"#;
    let outside = r#"{"patch":"","unavailable_reason":"pr_outside_workspace"}"#;
    let custom = r#"{"patch":"","unavailable_reason":"new","message":"Custom"}"#;
    transport.queue_ok("GET", &format!("{INFO}/diff"), [ok_patch, outside, custom]);
    let core = connected(transport);
    let read = || run(core.pull_request_patch("conv_a", Some(PR), None)).unwrap();
    let patch = read();
    assert!(patch.patch.starts_with("diff --git") && patch.unavailable.is_none());
    assert!(
        read()
            .unavailable
            .unwrap()
            .contains("outside this workspace")
    );
    assert_eq!(read().unavailable.as_deref(), Some("Custom"));
}

#[test]
fn link_unlink_and_edits_send_expected_payloads() {
    let c = connected(edit_routes());
    let linked = run(c.link_pull_request("conv_a", &format!(" {PR} "))).unwrap();
    assert_eq!(linked.selected_url.as_deref(), Some(PR));
    run(c.unlink_pull_request("conv_a", PR)).unwrap();
    let bug = ["bug".into()];
    let lbls = run(c.update_pull_request_labels("conv_a", PR, &bug, &[])).unwrap();
    assert_eq!(lbls[0].name, "bug");
    let offered = run(c.pull_request_repository_labels("conv_a", PR)).unwrap();
    assert!(offered.has_more && offered.items.len() == 2);
    let cands = run(c.pull_request_review_candidates("conv_a", PR)).unwrap();
    assert_eq!(cands.items[1].kind, RK::Team);
    let team = [ReviewerTarget {
        login: "core".into(),
        kind: RK::Team,
    }];
    let revs = run(c.update_pull_request_reviewers("conv_a", PR, &team, &[])).unwrap();
    assert_eq!(revs[0].state, RS::Pending);
    let opts = run(c.pull_request_merge_options("conv_a", PR)).unwrap();
    assert!(opts.methods == [M::Squash, M::Merge] && opts.default_method == Some(M::Squash));
    run(c.merge_pull_request("conv_a", PR, M::Squash, "abc")).unwrap();
    let cmt = run(c.post_pull_request_comment("conv_a", PR, "hi")).unwrap();
    assert_eq!(cmt.author.as_deref(), Some("me"));
    let dis = err(run(c.disable_pull_request_auto_merge("conv_a", PR)));
    assert!(
        matches!(dis, E::Rejected { status: 400, message } if message == "cannot disable auto-merge")
    );
    let b = c.transport().write_bodies();
    assert_eq!(b[0], json!({"url": PR, "action": "attach"}));
    assert_eq!(b[1], json!({"url": PR, "action": "remove"}));
    assert_eq!(b[2], json!({"pr_url": PR, "add": ["bug"], "remove": []}));
    let rev_want = json!({"pr_url": PR, "add": [{"login": "core", "kind": "team"}], "remove": []});
    let mg_want = json!({"pr_url": PR, "merge_method": "squash", "expected_head": "abc"});
    assert!(b[3] == rev_want && b[4] == mg_want);
    assert!(matches!(
        err(run(c.link_pull_request("conv_a", "  "))),
        E::InvalidInput { .. }
    ));
    let empty = err(run(c.merge_pull_request("conv_a", PR, M::Merge, "")));
    assert!(matches!(empty, E::InvalidInput { .. }));
}
