use serde_json::Value;

use super::test_support::summary_of;
use super::*;
use crate::client::pull_requests::PullRequestStatus;
use crate::client::session_search::SearchScope;
use crate::client::test_support::{
    RouteTransport, connected, core_ok, fixture_lines, json_str, path_of, query_value, run,
};

const FAMILY_PAGES: &str =
    "sessions/SessionFamilies--ExpandedPagesAppendMembersAfterTheirBoundary.jsonl";
const UPDATE_ROWS: &str = "sessions/SessionFamilies--UpdatesRowsReportFamilyOrNull.jsonl";

fn ids(sessions: &[SessionSummary]) -> String {
    sessions
        .iter()
        .map(|s| s.id.as_str())
        .collect::<Vec<_>>()
        .join(" ")
}
fn update_row(frame: usize) -> Value {
    fixture_lines(UPDATE_ROWS)[frame]["message"]["items"][0].clone()
}

#[test]
fn expanded_pages_and_family_metadata_updates() {
    let http = RouteTransport::local();
    http.load(FAMILY_PAGES);
    let core = connected(http);
    let first = run(core.session_page(None, 2)).unwrap();
    assert_eq!(ids(&first.sessions), "conv_solo conv_lead conv_peer");
    assert!(first.selected_rows == 2 && first.next_cursor.as_deref() == Some("conv_lead"));
    let [solo, lead, peer] = first.sessions.as_slice() else {
        panic!()
    };
    assert!(solo.family.is_none() && !lead.is_nested_member() && lead.is_pinned);
    assert!(peer.is_nested_member() && !peer.is_pinned && peer.family == lead.family);
    let second = run(core.session_page(Some("conv_lead"), 50)).unwrap();
    let peer_t = core.cached_summary("conv_peer").unwrap().title;
    assert!(
        ids(&second.sessions) == "conv_peer conv_old conv_lead" && peer_t == "Implementation v2"
    );
    let reqs = core.transport().taken();
    let reads: Vec<_> = reqs
        .iter()
        .filter(|r| path_of(r) == "/v1/sessions")
        .collect();
    assert!(
        reads.len() == 2
            && reads
                .iter()
                .all(|r| query_value(r, "expand_families").as_deref() == Some("true"))
    );
    let bar = core_ok("/v1/sessions", r#"{"data":[],"has_more":false}"#);
    run(bar.archived_session_page(None, 10)).unwrap();
    let last_req = || {
        bar.transport()
            .taken()
            .into_iter()
            .rfind(|r| path_of(r) == "/v1/sessions")
            .unwrap()
    };
    assert_eq!(
        query_value(&last_req(), "expand_families").as_deref(),
        Some("true")
    );
    run(bar.search_sessions("plan", SearchScope::Title, 10)).unwrap();
    assert_eq!(query_value(&last_req(), "expand_families"), None);

    let apply = |row| core.apply_session_rows(vec![row]).unwrap().pop().unwrap();
    assert!(apply(update_row(0)).is_nested_member() && apply(update_row(1)).family.is_none());
    let raw = r#"{"id":"peer","family":{"id":"lead","representative_id":"lead","pinned":true,"pinned_at":"9"}}"#;
    let member = summary_of(&json_str(raw), None, true);
    let kept = summary_of(&json_str(r#"{"id":"peer"}"#), Some(&member), true);
    let gone = summary_of(
        &json_str(r#"{"id":"peer","family":null}"#),
        Some(&member),
        true,
    );
    assert!(kept.family == member.family && gone.family.is_none());
    let mk = |rev, title, fam| {
        let mut s = SessionSummary::new("peer", title, "");
        (s.configuration_revision, s.family) = (Some(rev), fam);
        s
    };
    let (older, newer) = (mk(1, "Old", None), mk(2, "New", member.family));
    assert_eq!(older.preserving_newer_metadata(Some(&newer)), newer);
    let mut row = update_row(0);
    let pr_j = r#"{"url":"https://example.com/acme/app/pull/212","provider":"github","repository":"acme/app","number":212,"state":"MERGED","state_checked_at":1700000000.5,"title":"Ship","provider_display":{"number_prefix":"!","request_name":"merge request"}}"#;
    let lbl_j = r#"{"omnigent.scheduled_task_origin":"t1","omnigent.scheduled_task_initial_run":"r1","omnigent.archived_at":"1700000000"}"#;
    (row["pull_request"], row["labels"]) = (json_str(pr_j), json_str(lbl_j));
    let listed = apply(row.clone());
    let pr = listed.pull_request.as_ref().unwrap();
    assert!(pr.number == 212 && pr.status == PullRequestStatus::Merged && pr.number_prefix == "!");
    assert!(listed.is_automation_run && listed.archived_at == Some(1_700_000_000));
    row["pull_request"] = Value::Null;
    row["labels"] =
        json_str(r#"{"omnigent.scheduled_task_origin":"t1","omnigent.archived_at":"soon"}"#);
    let c = apply(row);
    assert!(c.pull_request.is_none() && !c.is_automation_run && c.archived_at.is_none());
}
