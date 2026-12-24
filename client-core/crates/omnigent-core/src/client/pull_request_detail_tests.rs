//! A pull request's live detail and the changes the panel makes to it.

use futures::executor::block_on;
use serde_json::{Value, json};

use super::SessionError;
use super::pull_request_detail::{
    CheckBucket, HOST_OFFLINE, PullRequestAvailability, PullRequestCondition, PullRequestDetail,
    PullRequestInfo, ReviewState, ReviewerKind,
};
use super::pull_request_edits::{MergeMethod, ReviewerTarget};
use super::pull_requests::PullRequestStatus;
use super::test_support::{
    Reply, RouteTransport, body_json, connected, query_value, still_pending,
};

const INFO: &str = "/v1/sessions/conv_a/resources/github";
const PR: &str = "https://github.com/o/r/pull/7";

fn info(body: &str) -> PullRequestInfo {
    PullRequestInfo::from_value(&serde_json::from_str(body).unwrap()).unwrap()
}

const READY: &str = r##"{"available":true,"branch":"fix","repo":{"name_with_owner":"o/r"},
  "selected_pr_url":"https://github.com/o/r/pull/7","provider":"github",
  "provider_display":{"display_name":"GitHub","number_prefix":"#"},
  "auth":{"authenticated":true},"capabilities":{"label_editing":true,"merging":true,"comment_posting":false},
  "tracking_available":true,"warnings":["slow"],"discovery_warnings":["gitlab down"],
  "prs":[{"url":"https://github.com/o/r/pull/7","host":"github.com","repository":"o/r","number":7,"title":"Fix","relationship":"created","state":"OPEN"}],
  "pr":{"number":7,"title":"Fix","state":"OPEN","url":"https://github.com/o/r/pull/7","is_draft":false,"head_sha":"abc",
        "checks":{"passing":2,"failing":0,"pending":0,"total":2,"runs":[{"name":"lint","bucket":"passing"},{"name":"x","bucket":"odd"}]},
        "comments":[{"author":"bob","body":"LGTM"}],
        "reviewers":[{"login":"core","kind":"team","state":"PENDING"},{"login":"bob","kind":"user","state":"APPROVED"}],
        "labels":[{"name":"bug","color":"d73a4a"}],"merge_state_status":"CLEAN","auto_merge":null}}"##;

fn edit_routes() -> RouteTransport {
    let transport = RouteTransport::local();
    transport
        .respond(
            Some("POST"),
            &format!("{INFO}/prs"),
            None,
            Reply::json(200, READY),
        )
        .respond(
            Some("POST"),
            &format!("{INFO}/labels"),
            None,
            Reply::json(200, r#"{"labels":[{"name":"bug","color":"d73a4a"}]}"#),
        )
        .respond(
            Some("GET"),
            &format!("{INFO}/labels"),
            None,
            Reply::json(
                200,
                r#"{"data":[{"name":"a"},{"name":"b"}],"has_more":true}"#,
            ),
        )
        .respond(
            Some("GET"),
            &format!("{INFO}/reviewers"),
            None,
            Reply::json(
                200,
                r#"{"data":[{"login":"ann","kind":"user"},{"login":"core","kind":"team"}]}"#,
            ),
        )
        .respond(
            Some("POST"),
            &format!("{INFO}/reviewers"),
            None,
            Reply::json(
                200,
                r#"{"reviewers":[{"login":"core","kind":"team","state":"PENDING"}]}"#,
            ),
        )
        .respond(
            Some("GET"),
            &format!("{INFO}/merge-options"),
            None,
            Reply::json(
                200,
                r#"{"methods":["squash","merge","octopus"],"default":"squash"}"#,
            ),
        )
        .respond(
            Some("POST"),
            &format!("{INFO}/merge"),
            None,
            Reply::json(200, "{}"),
        )
        .respond(
            Some("POST"),
            &format!("{INFO}/comments"),
            None,
            Reply::json(200, r#"{"comment":{"author":"me","body":"hi"}}"#),
        )
        .respond(
            Some("POST"),
            &format!("{INFO}/disable-auto-merge"),
            None,
            Reply::json(400, r#"{"detail":"cannot disable auto-merge"}"#),
        );
    transport
}

#[test]
fn info_decodes_detail_capabilities_and_provider_references() {
    let decoded = info(READY);
    assert_eq!(decoded.availability, PullRequestAvailability::Ready);
    assert_eq!(
        (
            decoded.provider_name.as_deref(),
            decoded.repository.as_deref()
        ),
        (Some("GitHub"), Some("o/r"))
    );
    assert_eq!(decoded.warnings, ["slow", "gitlab down"]);
    assert!(
        decoded.tracking_available
            && decoded.capabilities.merging
            && !decoded.capabilities.comment_posting
    );
    assert!(decoded.linked[0].hash_references && decoded.workspace_host.is_none());
    let pr = decoded.pull_request.unwrap();
    assert_eq!(
        (pr.condition, pr.checks.runs.len(), pr.checks.runs[0].bucket),
        (PullRequestCondition::Ready, 1, CheckBucket::Passing)
    );
    assert_eq!(pr.comments[0].author.as_deref(), Some("bob"));
    let reviewers = pr.reviewers.unwrap();
    assert_eq!(
        (reviewers[0].kind, reviewers[1].state),
        (ReviewerKind::Team, ReviewState::Approved)
    );
    assert_eq!(pr.labels.unwrap()[0].color.as_deref(), Some("d73a4a"));
    assert!(pr.reports_merge_state && pr.auto_merge.is_none());

    // Checkout host and provider-matched `#` reference gating.
    let mut payload: Value = serde_json::from_str(READY).unwrap();
    payload["workspace_repo"] = json!({"host": "example.com"});
    payload["prs"][0]["provider"] = "other".into();
    payload["prs"][0]["provider_display"] = json!({"id": "github", "number_prefix": "#"});
    let mismatch = PullRequestInfo::from_value(&payload).unwrap();
    assert_eq!(mismatch.workspace_host.as_deref(), Some("example.com"));
    assert!(!mismatch.linked[0].hash_references);
    payload["prs"][0]["provider_display"]["id"] = "other".into();
    assert!(PullRequestInfo::from_value(&payload).unwrap().linked[0].hash_references);
}

#[test]
fn condition_precedence_priority_and_stored_mapping() {
    use PullRequestCondition::{
        ChecksFailing, ChecksRunning, Closed, Conflict, Draft, Merged, Open, Ready, Unknown,
    };
    let none = r#"{"failing":0,"pending":0}"#;
    for (state, draft, checks, merge, expected) in [
        ("MERGED", false, none, "null", Merged),
        ("CLOSED", false, none, "null", Closed),
        ("OPEN", false, none, r#""DIRTY""#, Conflict),
        ("OPEN", true, r#"{"failing":1}"#, "null", ChecksFailing),
        ("OPEN", true, r#"{"pending":1}"#, "null", Draft),
        (
            "OPEN",
            false,
            r#"{"pending":1}"#,
            r#""CLEAN""#,
            ChecksRunning,
        ),
        ("OPEN", false, r#"{"partial":true}"#, r#""CLEAN""#, Open),
        ("OPEN", false, none, r#""BLOCKED""#, Open),
    ] {
        let body = format!(
            r#"{{"number":1,"title":"t","url":"u","state":"{state}","is_draft":{draft},"checks":{checks},"merge_state_status":{merge}}}"#
        );
        assert_eq!(
            PullRequestDetail::from_value(&serde_json::from_str(&body).unwrap())
                .unwrap()
                .condition,
            expected
        );
    }
    let ordered = [
        Conflict,
        ChecksFailing,
        Ready,
        ChecksRunning,
        Open,
        Draft,
        Unknown,
        Merged,
        Closed,
    ];
    assert_eq!(
        ordered.iter().map(|c| c.priority()).collect::<Vec<_>>(),
        [0, 1, 2, 3, 4, 5, 6, 7, 8]
    );
    assert_eq!(
        PullRequestCondition::of_stored(PullRequestStatus::Draft),
        Draft
    );
    let odd = PullRequestDetail::from_value(&json!({"number": 1, "url": "u", "title": "t", "state": "ODD", "auto_merge": {"merge_method": "SQUASH"}})).unwrap();
    assert_eq!(odd.condition, Unknown);
    assert_eq!(
        odd.auto_merge.unwrap().merge_method.as_deref(),
        Some("SQUASH")
    );
}

#[test]
fn availability_maps_repo_auth_and_fallback_reasons() {
    let base = r#""available":true,"repo":{"name_with_owner":"o/r"}"#;
    for (body, expected) in [
        (r#"{"available":false,"reason":"not_a_git_repo"}"#.to_owned(), PullRequestAvailability::NotAGitRepository),
        (r#"{"available":false,"reason":"unsupported_remote","remote_host":"git.x"}"#.to_owned(), PullRequestAvailability::UnsupportedRemote { remote_host: Some("git.x".to_owned()) }),
        (r#"{"available":true,"auth":{"authenticated":false,"cli":{"name":"gh","available":false}}}"#.to_owned(), PullRequestAvailability::NoCli { cli: "gh".to_owned() }),
        (r#"{"available":true,"auth":{"authenticated":false,"hint":"Run gh auth login"}}"#.to_owned(), PullRequestAvailability::RepositoryUnresolved { hint: Some("Run gh auth login".to_owned()) }),
        (format!(r#"{{{base},"branch":"b"}}"#), PullRequestAvailability::NoPullRequest),
        (format!(r#"{{{base},"warnings":["rate limited"]}}"#), PullRequestAvailability::Unavailable),
    ] {
        assert_eq!(info(&body).availability, expected);
    }
}

#[test]
fn info_reads_selected_pr_maps_failures_and_honors_disconnect() {
    let transport = RouteTransport::local();
    transport.enqueue(
        "GET",
        INFO,
        vec![
            Reply::json(200, READY),
            Reply::json(
                404,
                r#"{"error":{"message":"Resource 'github' not found"}}"#,
            ),
            Reply::json(
                404,
                r#"{"detail":"Session has no filesystem; GitHub API unavailable."}"#,
            ),
            Reply::json(
                503,
                r#"{"error":{"code":"runner_unavailable","message":"x"}}"#,
            ),
            Reply::json(400, r#"{"detail":"PR not associated"}"#),
            Reply::json(401, r#"{"detail":"expired"}"#),
        ],
    );
    let core = connected(transport);
    let read = || block_on(core.pull_request_info("conv_a", Some(PR)));
    assert_eq!(read().unwrap().availability, PullRequestAvailability::Ready);
    assert_eq!(
        read().unwrap().availability,
        PullRequestAvailability::HostOutdated
    );
    assert_eq!(
        read().unwrap().availability,
        PullRequestAvailability::Unavailable
    );
    assert_eq!(
        read(),
        Err(SessionError::HostOffline {
            message: HOST_OFFLINE.to_owned()
        })
    );
    assert_eq!(
        read(),
        Err(SessionError::Rejected {
            status: 400,
            message: "PR not associated".to_owned()
        })
    );
    assert!(matches!(read(), Err(SessionError::Unauthorized { .. })));
    assert!(!core.is_connected());
    let first = core
        .transport()
        .taken()
        .into_iter()
        .find(|r| r.url.contains(INFO))
        .unwrap();
    assert_eq!(query_value(&first, "pr_url").as_deref(), Some(PR));
    assert!(matches!(
        block_on(core.pull_request_info("../x", None)),
        Err(SessionError::InvalidIdentifier { .. })
    ));

    // Disconnect invalidates an in-flight read.
    let gated = RouteTransport::local();
    gated.ok(INFO, READY);
    let gate = gated.gate("GET", INFO);
    let core = connected(gated);
    let mut pending = std::pin::pin!(core.pull_request_info("conv_a", None));
    assert!(still_pending(pending.as_mut()));
    core.disconnect();
    gate.open();
    assert_eq!(block_on(pending), Err(SessionError::NotConnected));
}

#[test]
fn patch_reads_diff_and_unavailable_reasons() {
    let transport = RouteTransport::local();
    transport.enqueue(
        "GET",
        &format!("{INFO}/diff"),
        vec![
            Reply::json(200, r#"{"patch":"diff --git a/x b/x\n"}"#),
            Reply::json(
                200,
                r#"{"patch":"","unavailable_reason":"pr_outside_workspace"}"#,
            ),
            Reply::json(
                200,
                r#"{"patch":"","unavailable_reason":"new","message":"Custom"}"#,
            ),
        ],
    );
    let core = connected(transport);
    let patch = block_on(core.pull_request_patch("conv_a", Some(PR), None)).unwrap();
    assert!(patch.patch.starts_with("diff --git") && patch.unavailable.is_none());
    assert!(
        block_on(core.pull_request_patch("conv_a", Some(PR), None))
            .unwrap()
            .unavailable
            .unwrap()
            .contains("outside this workspace")
    );
    assert_eq!(
        block_on(core.pull_request_patch("conv_a", Some(PR), None))
            .unwrap()
            .unavailable
            .as_deref(),
        Some("Custom")
    );
}

#[test]
#[allow(clippy::too_many_lines, reason = "consolidated scenario test")]
fn link_unlink_and_edits_send_expected_payloads() {
    let core = connected(edit_routes());
    assert_eq!(
        block_on(core.link_pull_request("conv_a", &format!(" {PR} ")))
            .unwrap()
            .selected_url
            .as_deref(),
        Some(PR)
    );
    block_on(core.unlink_pull_request("conv_a", PR)).unwrap();
    assert_eq!(
        block_on(core.update_pull_request_labels("conv_a", PR, &["bug".into()], &[])).unwrap()[0]
            .name,
        "bug"
    );
    let offered = block_on(core.pull_request_repository_labels("conv_a", PR)).unwrap();
    assert!(offered.has_more && offered.items.len() == 2);
    assert_eq!(
        block_on(core.pull_request_review_candidates("conv_a", PR))
            .unwrap()
            .items[1]
            .kind,
        ReviewerKind::Team
    );
    let team = ReviewerTarget {
        login: "core".into(),
        kind: ReviewerKind::Team,
    };
    assert_eq!(
        block_on(core.update_pull_request_reviewers("conv_a", PR, &[team], &[])).unwrap()[0].state,
        ReviewState::Pending
    );
    let opts = block_on(core.pull_request_merge_options("conv_a", PR)).unwrap();
    assert_eq!(
        (opts.methods, opts.default_method),
        (
            vec![MergeMethod::Squash, MergeMethod::Merge],
            Some(MergeMethod::Squash)
        )
    );
    block_on(core.merge_pull_request("conv_a", PR, MergeMethod::Squash, "abc")).unwrap();
    assert_eq!(
        block_on(core.post_pull_request_comment("conv_a", PR, "hi"))
            .unwrap()
            .author
            .as_deref(),
        Some("me")
    );
    assert_eq!(
        block_on(core.disable_pull_request_auto_merge("conv_a", PR)),
        Err(SessionError::Rejected {
            status: 400,
            message: "cannot disable auto-merge".to_owned()
        })
    );
    let writes = core.transport().writes();
    assert_eq!(
        body_json(&writes[0]),
        json!({"url": PR, "action": "attach"})
    );
    assert_eq!(
        body_json(&writes[1]),
        json!({"url": PR, "action": "remove"})
    );
    assert_eq!(
        body_json(&writes[2]),
        json!({"pr_url": PR, "add": ["bug"], "remove": []})
    );
    assert_eq!(
        body_json(&writes[3]),
        json!({"pr_url": PR, "add": [{"login": "core", "kind": "team"}], "remove": []})
    );
    assert_eq!(
        body_json(&writes[4]),
        json!({"pr_url": PR, "merge_method": "squash", "expected_head": "abc"})
    );
    assert!(matches!(
        block_on(core.link_pull_request("conv_a", "  ")),
        Err(SessionError::InvalidInput { .. })
    ));
    assert!(matches!(
        block_on(core.merge_pull_request("conv_a", PR, MergeMethod::Merge, "")),
        Err(SessionError::InvalidInput { .. })
    ));
}
