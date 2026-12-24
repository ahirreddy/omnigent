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
    let session_id = id.into();
    ReadMark {
        session_id,
        last_seen,
        unread,
    }
}

fn list_row(extra: &str) -> Value {
    let mut item = json!({"id": "conv_a", "agent_id": "agent", "status": "idle", "created_at": 1, "updated_at": 50, "title": "A"});
    let more: Value = serde_json::from_str(extra).unwrap();
    for (key, val) in more.as_object().unwrap() {
        item[key] = val.clone();
    }
    item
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
    obs(&mut state, "b", 100, Some(400), true);
    assert_eq!(state.mark_seen("b", 200, Opened).unwrap().last_seen, 400);
    let mut legacy = ReadState::new();
    legacy.observe(&row("old", 500, None));
    assert!(!legacy.server_tracks_reads() && legacy.unread_ids() == BTreeSet::new());
    legacy.observe(&row("old", 600, None));
    assert_eq!(legacy.unread_ids(), BTreeSet::from(["old".into()]));
    legacy.remove(&["old".into()]);
    assert_eq!(legacy.unread_ids(), BTreeSet::new());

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
    obs(&mut state, "a", 320, Some(330), false);
    obs(&mut state, "a", 320, Some(319), true);
    assert!(state.is_unread("a"));
    state.clear();
    obs(&mut state, "b", 100, Some(100), false);
    assert_eq!(state.mark_unread("b"), Some(mark("b", 99, true)));
    assert!(state.mark_unread("b").is_none());
    assert!(state.mark_seen("b", 120, Viewing).is_none() && state.is_unread("b"));
}

#[test]
fn muted_projects_list_decoding_and_put_read_state_errors() {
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
    assert!(state.is_unread("member"));
    state.set_projects(std::slice::from_ref(&project), Some("viewer"));
    assert!(!state.is_unread("member"));
    assert_eq!(state.muted_unseen_ids(), BTreeSet::from(["member".into()]));
    assert!(state.mark_unread("member").is_none());
    assert_eq!(
        state.mark_seen("member", 170, Opened),
        Some(mark("member", 170, false))
    );
    assert_eq!(state.muted_unseen_ids(), BTreeSet::new());
    let mut other = row("other", 2, Some(srv(Some(1), true)));
    (other.project_label, other.owner) = (Some(project.name), Some("another".into()));
    state.observe(&other);
    assert!(state.is_unread("other") && !state.is_muted("other"));

    let core = connected(RouteTransport::local());
    for (raw, seen, unread) in [
        ("40,false", Some(40), false),
        ("", Some(40), false),
        ("null,true", None, true),
    ] {
        let extra = raw.split_once(',').map_or_else(
            || "{}".into(),
            |(ls, ur)| format!(r#"{{"viewer_last_seen":{ls},"viewer_unread":{ur}}}"#),
        );
        let got = core.apply_session_rows(vec![list_row(&extra)]).unwrap();
        assert_eq!(got[0].viewer_read, Some(srv(seen, unread)));
    }
    let path = "/v1/sessions/conv_a/read-state";
    let tr = RouteTransport::local();
    tr.respond(Some("PUT"), path, None, Reply::json(204, ""));
    let core = connected(tr);
    let item = mark("conv_a", 1_717_000_000, false);
    assert_eq!(block_on(core.put_read_state(&item)), Ok(()));
    let writes = core.transport().writes();
    let body: Value = serde_json::from_slice(writes[0].body.as_deref().unwrap()).unwrap();
    assert!(writes.len() == 1 && writes[0].method == "PUT");
    assert_eq!(body, json!({"last_seen": 1_717_000_000, "unread": false}));
    let tr = RouteTransport::local();
    let forbidden = Reply::json(403, r#"{"detail":"Forbidden"}"#);
    tr.respond(Some("PUT"), path, None, forbidden);
    assert_eq!(
        block_on(connected(tr).put_read_state(&item)),
        Err(SessionError::Forbidden)
    );
    let mut bad = item;
    bad.session_id = "../info".into();
    let res = block_on(connected(RouteTransport::local()).put_read_state(&bad));
    assert!(matches!(res, Err(SessionError::InvalidIdentifier { .. })));
}
