use super::test_support::summary_of;
use super::*;
use crate::client::pull_requests::PullRequestStatus;
use crate::client::session_search::SearchScope;
use crate::client::test_support::prelude::*;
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
    let core = core_local();
    core.transport().load(FAMILY_PAGES);
    let first = run(core.session_page(None, 2)).unwrap();
    let [solo, lead, peer] = first.sessions.as_slice() else {
        panic!()
    };
    let second = run(core.session_page(Some("conv_lead"), 50)).unwrap();
    let peer_t = core.cached_summary("conv_peer").unwrap().title;
    let reqs = core.transport().taken();
    let reads: Vec<_> = reqs
        .iter()
        .filter(|r| path_of(r) == "/v1/sessions")
        .collect();
    let bar = core_ok("/v1/sessions", r#"{"data":[],"has_more":false}"#);
    let last_exp = || {
        query_value(
            &bar.transport()
                .taken()
                .into_iter()
                .rfind(|r| path_of(r) == "/v1/sessions")
                .unwrap(),
            "expand_families",
        )
    };
    run(bar.archived_session_page(None, 10)).unwrap();
    let arch_exp = last_exp();
    run(bar.search_sessions("plan", SearchScope::Title, 10)).unwrap();
    let search_exp = last_exp();
    let apply = |row| core.apply_session_rows(vec![row]).unwrap().pop().unwrap();
    let member = summary_of(
        &json!({"id": "peer", "family": {"id": "lead", "representative_id": "lead", "pinned": true, "pinned_at": "9"}}),
        None,
        true,
    );
    let kept = summary_of(&json!({"id": "peer"}), Some(&member), true);
    let gone = summary_of(&json!({"id": "peer", "family": null}), Some(&member), true);
    let mk = |rev, title, fam| {
        let mut s = SessionSummary::new("peer", title, "");
        (s.configuration_revision, s.family) = (Some(rev), fam);
        s
    };
    let (older, newer) = (mk(1, "Old", None), mk(2, "New", member.family.clone()));
    let mut row = update_row(0);
    (row["pull_request"], row["labels"]) = (
        json_str(
            r#"{"url":"https://example.com/acme/app/pull/212","provider":"github","repository":"acme/app","number":212,"state":"MERGED","state_checked_at":1700000000.5,"title":"Ship","provider_display":{"number_prefix":"!","request_name":"merge request"}}"#,
        ),
        json!({"omnigent.scheduled_task_origin": "t1", "omnigent.scheduled_task_initial_run": "r1", "omnigent.archived_at": "1700000000"}),
    );
    let listed = apply(row.clone());
    let pr = listed.pull_request.as_ref().unwrap();
    (row["pull_request"], row["labels"]) = (
        Value::Null,
        json!({"omnigent.scheduled_task_origin": "t1", "omnigent.archived_at": "soon"}),
    );
    let cleared = apply(row);
    asserts! {
        first.selected_rows == 2 && first.next_cursor.as_deref() == Some("conv_lead");
        solo.family.is_none() && !lead.is_nested_member() && lead.is_pinned && peer.is_nested_member() && !peer.is_pinned && peer.family == lead.family;
        reads.len() == 2 && reads.iter().all(|r| query_value(r, "expand_families").as_deref() == Some("true"));
        apply(update_row(0)).is_nested_member() && apply(update_row(1)).family.is_none() && kept.family == member.family && gone.family.is_none();
        pr.number == 212 && pr.status == PullRequestStatus::Merged && pr.number_prefix == "!" && listed.is_automation_run && listed.archived_at == Some(1_700_000_000);
        cleared.pull_request.is_none() && !cleared.is_automation_run && cleared.archived_at.is_none();
    }
    eqs! {
        (ids(&first.sessions).as_str(), ids(&second.sessions).as_str(), peer_t.as_str()) => ("conv_solo conv_lead conv_peer", "conv_peer conv_old conv_lead", "Implementation v2");
        (arch_exp.as_deref(), search_exp, older.preserving_newer_metadata(Some(&newer))) => (Some("true"), None, newer);
    }
}
