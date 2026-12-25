//! Read state: unseen rules with the server authoritative, `viewer_*` decoding, and
//! `PUT /v1/sessions/{id}/read-state`.

use futures::executor::block_on;
use serde_json::{Value, json};

use super::SeenReason::{Opened, Viewing};
use super::*;
use crate::client::SessionError;
use crate::client::sessions::ViewerRead;
use crate::client::test_support::{Reply, RouteTransport, connected};

fn row(id: &str, updated_at: i64, read: Option<ViewerRead>) -> SessionSummary {
    let mut item = SessionSummary::new(id, id, "");
    (item.updated_at, item.viewer_read) = (updated_at, read);
    item
}
const fn srv(last_seen: Option<i64>, unread: bool) -> ViewerRead {
    ViewerRead { last_seen, unread }
}
fn obs(state: &mut ReadState, id: &str, at: i64, seen: Option<i64>, unread: bool) {
    state.observe(&row(id, at, Some(srv(seen, unread))));
}
fn mark(id: &str, last_seen: i64, unread: bool) -> ReadMark {
    ReadMark {
        session_id: id.into(),
        last_seen,
        unread,
    }
}

#[test]
fn baseline_unread_running_suppression_explicit_unread_and_mark_seen() {
    let mut item = row("outside-list", 160, Some(srv(Some(100), false)));
    assert!(reported_unseen(&item));
    item.status = SummaryStatus::Running;
    assert!(!reported_unseen(&item));
    item.viewer_read = Some(srv(None, true));
    assert!(reported_unseen(&item));
    let mut state = ReadState::new();
    obs(&mut state, "a", 100, Some(100), false);
    assert!(!state.is_unread("a"));
    obs(&mut state, "a", 160, Some(100), false);
    assert!(state.is_unread("a"));
    assert_eq!(
        state.mark_seen("a", 150, Opened),
        Some(mark("a", 160, false))
    );
    obs(&mut state, "a", 160, Some(100), false);
    assert!(!state.is_unread("a") && state.mark_seen("a", 155, Viewing).is_none());
    let mut legacy = ReadState::new();
    legacy.observe(&row("old", 500, None));
    assert!(!legacy.server_tracks_reads() && legacy.unread_ids().is_empty());
    legacy.observe(&row("old", 600, None));
    assert_eq!(legacy.unread_ids(), BTreeSet::from(["old".into()]));
    state.clear();
    obs(&mut state, "a", 305, Some(300), false);
    let written = state.mark_seen("a", 310, Opened).unwrap();
    state.mark_written(&written);
    obs(&mut state, "a", 320, Some(319), true);
    assert!(state.is_unread("a") && state.mark_seen("a", 330, Viewing).is_none());
    assert_eq!(
        state.mark_seen("a", 330, Opened),
        Some(mark("a", 330, false))
    );
    obs(&mut state, "b", 100, Some(100), false);
    assert_eq!(state.mark_unread("b"), Some(mark("b", 99, true)));
    assert!(state.mark_seen("b", 120, Viewing).is_none() && state.is_unread("b"));
}

#[test]
fn muted_projects_list_decoding_and_put_read_state() {
    let mut state = ReadState::new();
    let project = ProjectSummary {
        id: Some("p".into()),
        name: "Work".into(),
        icon: None,
        muted: true,
    };
    let mut member = row("member", 160, Some(srv(Some(100), false)));
    (member.project_id, member.owner) = (project.id.clone(), Some("viewer".into()));
    state.observe(&member);
    state.set_projects(std::slice::from_ref(&project), Some("viewer"));
    assert!(
        !state.is_unread("member") && state.muted_unseen_ids() == BTreeSet::from(["member".into()])
    );
    assert_eq!(
        state.mark_seen("member", 170, Opened),
        Some(mark("member", 170, false))
    );
    assert!(state.muted_unseen_ids().is_empty());

    let core = connected(RouteTransport::local());
    for (extra, seen, unread) in [
        (
            r#"{"viewer_last_seen":40,"viewer_unread":false}"#,
            Some(40),
            false,
        ),
        ("{}", Some(40), false),
        (
            r#"{"viewer_last_seen":null,"viewer_unread":true}"#,
            None,
            true,
        ),
    ] {
        let mut v = json!({"id": "conv_a", "agent_id": "a", "status": "idle", "created_at": 1, "updated_at": 50, "title": "A"});
        for (k, val) in serde_json::from_str::<Value>(extra)
            .unwrap()
            .as_object()
            .unwrap()
        {
            v[k] = val.clone();
        }
        assert_eq!(
            core.apply_session_rows(vec![v]).unwrap()[0].viewer_read,
            Some(srv(seen, unread))
        );
    }
    let path = "/v1/sessions/conv_a/read-state";
    let tr = RouteTransport::local();
    tr.respond(Some("PUT"), path, None, Reply::json(204, ""));
    let core = connected(tr);
    let item = mark("conv_a", 1_717_000_000, false);
    assert_eq!(block_on(core.put_read_state(&item)), Ok(()));
    let body: Value =
        serde_json::from_slice(core.transport().writes()[0].body.as_deref().unwrap()).unwrap();
    assert_eq!(body, json!({"last_seen": 1_717_000_000, "unread": false}));
    core.transport().respond(
        Some("PUT"),
        path,
        None,
        Reply::json(403, r#"{"detail":"Forbidden"}"#),
    );
    assert_eq!(
        block_on(core.put_read_state(&item)),
        Err(SessionError::Forbidden)
    );
}
