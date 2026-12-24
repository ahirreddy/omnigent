use futures::executor::block_on;
use serde_json::{Value, json};

use super::test_support::summary_of;
use super::*;
use crate::client::pull_requests::PullRequestStatus;
use crate::client::session_search::SearchScope;
use crate::client::test_support::{RouteTransport, connected, fixture_lines, path_of, query_value};

const FAMILY_PAGES: &str =
    "sessions/SessionFamilies--ExpandedPagesAppendMembersAfterTheirBoundary.jsonl";
const UPDATE_ROWS: &str = "sessions/SessionFamilies--UpdatesRowsReportFamilyOrNull.jsonl";

fn ids(sessions: &[SessionSummary]) -> Vec<&str> {
    sessions.iter().map(|s| s.id.as_str()).collect()
}

fn update_row(frame: usize) -> Value {
    fixture_lines(UPDATE_ROWS)[frame]["message"]["items"][0].clone()
}

#[test]
fn expanded_pages_append_members_and_only_sidebar_reads_expand() {
    let transport = RouteTransport::local();
    transport.load(FAMILY_PAGES);
    let core = connected(transport);
    let first = block_on(core.session_page(None, 2)).unwrap();
    assert_eq!(
        ids(&first.sessions),
        ["conv_solo", "conv_lead", "conv_peer"]
    );
    assert_eq!(
        (first.selected_rows, first.next_cursor.as_deref()),
        (2, Some("conv_lead"))
    );
    let [solo, lead, peer] = first.sessions.as_slice() else {
        panic!("three rows")
    };
    assert!(solo.family.is_none() && !lead.is_nested_member() && lead.is_pinned);
    assert!(peer.is_nested_member() && !peer.is_pinned && peer.family == lead.family);

    let second = block_on(core.session_page(Some("conv_lead"), 50)).unwrap();
    assert_eq!(
        ids(&second.sessions),
        ["conv_peer", "conv_old", "conv_lead"]
    );
    assert_eq!(
        core.cached_summary("conv_peer").map(|r| r.title).as_deref(),
        Some("Implementation v2")
    );
    let reads: Vec<_> = core
        .transport()
        .taken()
        .into_iter()
        .filter(|r| path_of(r) == "/v1/sessions")
        .collect();
    assert!(
        reads.len() == 2
            && reads
                .iter()
                .all(|r| query_value(r, "expand_families").as_deref() == Some("true"))
    );

    let sidebar = connected(RouteTransport::local());
    sidebar
        .transport()
        .ok("/v1/sessions", r#"{"data":[],"has_more":false}"#);
    let expand = || {
        query_value(
            &sidebar
                .transport()
                .taken()
                .into_iter()
                .rfind(|r| path_of(r) == "/v1/sessions")
                .unwrap(),
            "expand_families",
        )
    };
    block_on(sidebar.archived_session_page(None, 10)).unwrap();
    assert_eq!(expand().as_deref(), Some("true"));
    block_on(sidebar.search_sessions("plan", SearchScope::Title, 10)).unwrap();
    assert_eq!(expand(), None);
}

#[test]
fn family_metadata_updates_clears_and_preserves_newer_revision() {
    let core = connected(RouteTransport::local());
    assert!(core.apply_session_rows(vec![update_row(0)]).unwrap()[0].is_nested_member());
    assert_eq!(
        core.apply_session_rows(vec![update_row(1)]).unwrap()[0].family,
        None
    );
    let mut without = update_row(0);
    without.as_object_mut().unwrap().remove("family");
    assert_eq!(
        core.apply_session_rows(vec![without]).unwrap()[0].family,
        None
    );

    let family =
        json!({"id": "lead", "representative_id": "lead", "pinned": true, "pinned_at": "9"});
    let member = summary_of(&json!({"id": "peer", "family": family}), None, true);
    let known = member.family.clone().unwrap();
    assert_eq!(
        summary_of(&json!({"id": "peer"}), Some(&member), true).family,
        Some(known)
    );
    assert_eq!(
        summary_of(&json!({"id": "peer", "family": null}), Some(&member), true).family,
        None
    );

    let older = SessionSummary {
        configuration_revision: Some(1),
        ..SessionSummary::new("peer", "Old", "")
    };
    let newer = SessionSummary {
        configuration_revision: Some(2),
        family: member.family,
        ..SessionSummary::new("peer", "New", "")
    };
    assert_eq!(older.preserving_newer_metadata(Some(&newer)), newer);
    let cleared = SessionSummary {
        configuration_revision: Some(3),
        family: None,
        ..newer.clone()
    };
    assert_eq!(newer.preserving_newer_metadata(Some(&cleared)), cleared);
}

#[test]
fn list_rows_decode_pull_request_automation_and_archive_labels() {
    let core = connected(RouteTransport::local());
    let mut row = update_row(0);
    row["pull_request"] = json!({
        "url": "https://example.com/acme/app/pull/212", "provider": "github", "repository": "acme/app",
        "number": 212, "state": "MERGED", "state_checked_at": 1_700_000_000.5, "title": "Ship retry",
        "provider_display": {"number_prefix": "!", "request_name": "merge request"},
    });
    row["labels"] = json!({"omnigent.scheduled_task_origin": "t1", "omnigent.scheduled_task_initial_run": "r1", "omnigent.archived_at": "1700000000"});
    let listed = core.apply_session_rows(vec![row.clone()]).unwrap();
    let pr = listed[0].pull_request.as_ref().unwrap();
    assert_eq!(
        (pr.number, pr.status, pr.checked_at),
        (212, PullRequestStatus::Merged, Some(1_700_000_000))
    );
    assert_eq!(
        (pr.number_prefix.as_str(), pr.request_name.as_deref()),
        ("!", Some("merge request"))
    );
    assert!(listed[0].is_automation_run && listed[0].archived_at == Some(1_700_000_000));

    row.as_object_mut().unwrap().remove("labels");
    assert_eq!(
        core.apply_session_rows(vec![row.clone()]).unwrap()[0].archived_at,
        Some(1_700_000_000)
    );
    row["pull_request"] = Value::Null;
    row["labels"] = json!({"omnigent.scheduled_task_origin": "t1", "omnigent.archived_at": "soon"});
    let cleared = core.apply_session_rows(vec![row.clone()]).unwrap();
    assert!(
        cleared[0].pull_request.is_none()
            && !cleared[0].is_automation_run
            && cleared[0].archived_at.is_none()
    );
    row["labels"] = json!({"omnigent.scheduled_task_launch": "t1"});
    assert!(core.apply_session_rows(vec![row]).unwrap()[0].is_automation_run);
}
