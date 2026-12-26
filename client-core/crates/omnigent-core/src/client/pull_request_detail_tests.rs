//! A pull request's live detail, availability mapping, polling helpers, and disconnect handling.

use super::pull_request_detail::{
    HOST_OFFLINE, PULL_REQUEST_LIST_POLL_MS, PullRequestAvailability as Av,
    PullRequestCondition as C, PullRequestDetail, PullRequestInfo, host_offline_retry_delay_ms,
    linked_poll_ms,
};
use super::pull_requests::PullRequestStatus as S;
use super::test_support::prelude::*;
use SessionError as E;

const INFO: &str = "/v1/sessions/conv_a/resources/github";
const PR: &str = "https://github.com/o/r/pull/7";
const READY: &str = r##"{"available":true,"branch":"fix","repo":{"name_with_owner":"o/r"},"selected_pr_url":"https://github.com/o/r/pull/7","provider":"github","provider_display":{"display_name":"GitHub","number_prefix":"#"},"auth":{"authenticated":true},"warnings":["slow"],"prs":[{"url":"https://github.com/o/r/pull/7","host":"github.com","repository":"o/r","number":7,"title":"Fix","relationship":"created","state":"OPEN"}],"pr":{"number":7,"title":"Fix","state":"OPEN","url":"https://github.com/o/r/pull/7","is_draft":false,"checks":{"passing":2,"failing":0,"pending":0,"total":2},"merge_state_status":"CLEAN"}}"##;

fn info(body: &str) -> PullRequestInfo {
    PullRequestInfo::from_value(&json_str(body)).unwrap()
}

#[test]
fn info_conditions_availability_and_polling_helpers() {
    let detail = info(READY);
    let pr = detail.pull_request.unwrap();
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
    let retry = host_offline_retry_delay_ms;
    asserts! {
        detail.linked[0].hash_references; detail.workspace_host.is_none(); !mapped.linked[0].hash_references;
        C::Conflict.priority() < C::Ready.priority(); C::Ready.priority() < C::Closed.priority();
        linked_poll_ms(&[S::Merged]).is_none();
        linked_poll_ms(&[S::Closed, S::Draft]) == Some(PULL_REQUEST_LIST_POLL_MS);
    }
    chk! {
        info(r#"{"available":true,"auth":{"authenticated":false,"cli":{"name":"gh","available":false}}}"#).availability => Av::NoCli { cli } if cli == "gh";
        info(r#"{"available":true,"auth":{"authenticated":false,"hint":"Run gh auth login"}}"#).availability => Av::RepositoryUnresolved { hint } if hint.as_deref() == Some("Run gh auth login");
    }
    eqs! {
        (detail.availability, pr.condition, pr.number, pr.title.as_str(), pr.url.as_str()) => (Av::Ready, C::Ready, 7, "Fix", PR);
        (mapped.workspace_host.as_deref(), C::of_stored(S::Draft)) => (Some("example.com"), C::Draft);
        (info(r#"{"available":false,"reason":"not_a_git_repo"}"#).availability, info(r#"{"available":true,"repo":{"name_with_owner":"o/r"},"branch":"b"}"#).availability) => (Av::NotAGitRepository, Av::NoPullRequest);
        ((0..6).map(retry).collect::<Vec<_>>(), retry(12), retry(13)) => (vec![Some(1_000), Some(2_000), Some(4_000), Some(8_000), Some(15_000), Some(15_000)], Some(15_000), None);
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
