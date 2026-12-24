//! Read state: unseen rules with the server authoritative, `viewer_*` decoding, and
//! `PUT /v1/sessions/{id}/read-state`.

use futures::executor::block_on;
use serde_json::{Value, json};

use super::*;
use crate::client::SessionError;
use crate::client::sessions::ViewerRead;
use crate::client::test_support::{Reply, RouteTransport, connected};

fn row(id: &str, updated_at: i64, read: Option<ViewerRead>) -> SessionSummary {
    SessionSummary {
        updated_at,
        viewer_read: read,
        ..SessionSummary::new(id, id, "")
    }
}

const fn server(last_seen: Option<i64>, unread: bool) -> ViewerRead {
    ViewerRead { last_seen, unread }
}

fn list_row(extra: &Value) -> Value {
    let mut row = json!({
        "id": "conv_a", "agent_id": "agent", "status": "idle",
        "created_at": 1, "updated_at": 50, "title": "A"
    });
    for (key, value) in extra.as_object().unwrap() {
        row[key] = value.clone();
    }
    row
}

#[test]
fn baseline_unread_running_suppression_and_mark_seen() {
    let mut summary = row("outside-list", 160, Some(server(Some(100), false)));
    assert!(reported_unseen(&summary));
    summary.status = SummaryStatus::Running;
    assert!(!reported_unseen(&summary));
    summary.viewer_read = Some(server(None, true));
    assert!(reported_unseen(&summary));

    let mut state = ReadState::new();
    state.observe(&row("a", 100, Some(server(Some(100), false))));
    assert!(!state.is_unread("a"));
    state.observe(&row("a", 160, Some(server(Some(100), false))));
    assert!(state.is_unread("a"));
    assert_eq!(
        state.mark_seen("a", 150, SeenReason::Opened),
        Some(ReadMark {
            session_id: "a".into(),
            last_seen: 160,
            unread: false,
        })
    );
    assert!(!state.is_unread("a"));
    // Stale server report before write lands does not revert local mark.
    state.observe(&row("a", 160, Some(server(Some(100), false))));
    assert!(!state.is_unread("a"));
    assert_eq!(state.mark_seen("a", 155, SeenReason::Viewing), None);

    // Baseline never moves backward below another device's higher baseline.
    state.observe(&row("b", 100, Some(server(Some(400), true))));
    assert_eq!(
        state
            .mark_seen("b", 200, SeenReason::Opened)
            .unwrap()
            .last_seen,
        400
    );

    // Legacy server without viewer fields tracks as of first sight.
    let mut legacy = ReadState::new();
    legacy.observe(&row("old", 500, None));
    assert!(!legacy.server_tracks_reads());
    assert!(legacy.unread_ids().is_empty());
    legacy.observe(&row("old", 600, None));
    assert_eq!(legacy.unread_ids(), BTreeSet::from(["old".to_owned()]));
    legacy.remove(&["old".to_owned()]);
    assert!(legacy.unread_ids().is_empty());
}

#[test]
fn explicit_unread_and_mark_unread_require_open_to_clear() {
    let mut state = ReadState::new();
    state.observe(&row("a", 305, Some(server(Some(300), false))));
    let mark = state.mark_seen("a", 310, SeenReason::Opened).unwrap();
    state.mark_written(&mark);

    // Another device marks unread: Viewing keeps it unread, Opened clears it.
    state.observe(&row("a", 320, Some(server(Some(319), true))));
    assert!(state.is_unread("a"));
    assert_eq!(state.mark_seen("a", 330, SeenReason::Viewing), None);
    assert!(state.is_unread("a"));
    assert_eq!(
        state.mark_seen("a", 330, SeenReason::Opened),
        Some(ReadMark {
            session_id: "a".into(),
            last_seen: 330,
            unread: false,
        })
    );
    // Server echoing the mark settles it so later explicit unread wins again.
    state.observe(&row("a", 320, Some(server(Some(330), false))));
    state.observe(&row("a", 320, Some(server(Some(319), true))));
    assert!(state.is_unread("a"));

    // Local mark_unread sets last_seen below updated_at and ignores Viewing.
    state.clear();
    state.observe(&row("b", 100, Some(server(Some(100), false))));
    assert_eq!(
        state.mark_unread("b"),
        Some(ReadMark {
            session_id: "b".into(),
            last_seen: 99,
            unread: true,
        })
    );
    assert_eq!(state.mark_unread("b"), None);
    assert_eq!(state.mark_seen("b", 120, SeenReason::Viewing), None);
    assert!(state.is_unread("b"));
}

#[test]
fn muted_sessions_and_projects_hide_unread_but_allow_marking_seen() {
    let mut state = ReadState::new();
    let project = ProjectSummary {
        id: Some("p".into()),
        name: "Work".into(),
        icon: None,
        muted: true,
    };
    let mut member = row("member", 160, Some(server(Some(100), false)));
    member.project_id = project.id.clone();
    member.owner = Some("viewer".into());
    state.observe(&member);
    assert!(state.is_unread("member"));

    state.set_projects(std::slice::from_ref(&project), Some("viewer"));
    assert!(!state.is_unread("member"));
    assert_eq!(
        state.muted_unseen_ids(),
        BTreeSet::from(["member".to_owned()])
    );
    assert_eq!(state.mark_unread("member"), None);
    assert_eq!(
        state.mark_seen("member", 170, SeenReason::Opened),
        Some(ReadMark {
            session_id: "member".into(),
            last_seen: 170,
            unread: false,
        })
    );
    assert!(state.muted_unseen_ids().is_empty());

    // Another owner's session in the same project is not muted by viewer's project mute.
    let mut other = row("other", 2, Some(server(Some(1), true)));
    other.project_label = Some(project.name);
    other.owner = Some("another".into());
    state.observe(&other);
    assert!(state.is_unread("other"));
    assert!(!state.is_muted("other"));
}

#[test]
fn list_rows_decode_viewer_fields_and_preserve_sparse_updates() {
    let core = connected(RouteTransport::local());
    let summaries = core
        .apply_session_rows(vec![list_row(
            &json!({"viewer_last_seen": 40, "viewer_unread": false}),
        )])
        .unwrap();
    assert_eq!(summaries[0].viewer_read, Some(server(Some(40), false)));
    let sparse = core.apply_session_rows(vec![list_row(&json!({}))]).unwrap();
    assert_eq!(sparse[0].viewer_read, Some(server(Some(40), false)));
    let never = core
        .apply_session_rows(vec![list_row(
            &json!({"viewer_last_seen": null, "viewer_unread": true}),
        )])
        .unwrap();
    assert_eq!(never[0].viewer_read, Some(server(None, true)));
}

#[test]
fn put_read_state_sends_payload_and_maps_errors() {
    let transport = RouteTransport::local();
    transport.respond(
        Some("PUT"),
        "/v1/sessions/conv_a/read-state",
        None,
        Reply::json(204, ""),
    );
    let core = connected(transport);
    let mark = ReadMark {
        session_id: "conv_a".into(),
        last_seen: 1_717_000_000,
        unread: false,
    };
    assert_eq!(block_on(core.put_read_state(&mark)), Ok(()));
    let writes = core.transport().writes();
    assert_eq!(writes.len(), 1);
    assert_eq!(writes[0].method, "PUT");
    let body: Value = serde_json::from_slice(writes[0].body.as_deref().unwrap()).unwrap();
    assert_eq!(body, json!({"last_seen": 1_717_000_000, "unread": false}));

    let transport = RouteTransport::local();
    transport.respond(
        Some("PUT"),
        "/v1/sessions/conv_a/read-state",
        None,
        Reply::json(403, r#"{"detail":"Forbidden"}"#),
    );
    assert_eq!(
        block_on(connected(transport).put_read_state(&mark)),
        Err(SessionError::Forbidden)
    );
    let bad = ReadMark {
        session_id: "../info".into(),
        ..mark
    };
    assert!(matches!(
        block_on(connected(RouteTransport::local()).put_read_state(&bad)),
        Err(SessionError::InvalidIdentifier { .. })
    ));
}
