//! List-row edits over the fake host: the list changes before the server answers.

use std::cell::RefCell;
use std::rc::Rc;

use crate::errors::{CoreError, SessionErrorKind};
use crate::events::CoreEvent;
use crate::host::{ConnectionFailure, SocketEnd, SocketMessage};
use crate::sessions::{SessionChange, SessionListChange, SessionSummary};
use crate::test_support::{Harness, connected, json};

/// Two rows of the recorded list.
const FIRST: &str = "1a96db016a85409ab884278d2ab31dfc";
const SECOND: &str = "e4c1ef06c8b844a6bb414db5efe0df7e";

fn path(session_id: &str) -> String {
    format!("/v1/sessions/{session_id}")
}

/// A server row for `session_id` with `fields` (JSON members) added.
fn row(session_id: &str, fields: &str) -> String {
    format!(
        r#"{{"id":"{session_id}","status":"idle","created_at":1,"permission_level":4,"owner":"local"{fields}}}"#
    )
}

fn answers(harness: &Harness, session_id: &str, fields: &str) {
    harness.http.route_method(
        "PATCH",
        &path(session_id),
        json(200, &row(session_id, fields)),
    );
}

/// The list changes in `events`: the rows of each upsert, or the ids of each removal.
fn list_changes(events: &[CoreEvent]) -> Vec<Result<Vec<SessionSummary>, Vec<String>>> {
    events
        .iter()
        .filter_map(|event| match event {
            CoreEvent::SessionListChanged {
                change: SessionListChange::Upsert { sessions },
            } => Some(Ok(sessions.clone())),
            CoreEvent::SessionListChanged {
                change: SessionListChange::Remove { ids },
            } => Some(Err(ids.clone())),
            _ => None,
        })
        .collect()
}

/// The single list change in `events`, as its upserted rows.
fn shown(events: &[CoreEvent]) -> Vec<SessionSummary> {
    let mut changes = list_changes(events);
    assert_eq!(changes.len(), 1, "{changes:?}");
    changes.remove(0).expect("an upsert")
}

fn kind(error: &CoreError) -> SessionErrorKind {
    match error {
        CoreError::Session { kind, .. } => *kind,
        other => panic!("expected a session error: {other:?}"),
    }
}

fn start_edit(
    harness: &mut Harness,
    session_id: &'static str,
    change: SessionChange,
) -> Rc<RefCell<Option<Result<SessionSummary, CoreError>>>> {
    let core = harness.core.clone();
    harness.start(async move { core.edit_session(session_id.into(), change).await })
}

#[test]
fn each_kind_of_edit_shows_on_its_row_before_the_server_answers() {
    type Check = fn(&SessionSummary) -> bool;
    let cases: [(SessionChange, &str, Check); 4] = [
        (
            SessionChange::Title {
                title: "New".into(),
            },
            r#","title":"New""#,
            |row| row.title == "New",
        ),
        (
            SessionChange::Pinned { pinned: true },
            r#","labels":{"omnigent.pinned":"1800000000000"}"#,
            |row| row.is_pinned,
        ),
        (
            SessionChange::Project {
                project_id: Some("p1".into()),
            },
            r#","project_id":"p1""#,
            |row| row.project_id.as_deref() == Some("p1"),
        ),
        (
            SessionChange::Archived {
                archived: true,
                delete_worktree: false,
            },
            r#","archived":true"#,
            |row| row.is_archived,
        ),
    ];
    let mut harness = connected();
    for (change, answer, changed) in cases {
        answers(&harness, FIRST, answer);
        let release = harness.http.hold(&path(FIRST));
        harness.events.take();
        let saved = start_edit(&mut harness, FIRST, change.clone());

        let rows = shown(&harness.events.take());
        assert_eq!(rows.len(), 1);
        assert!(changed(&rows[0]), "{change:?}: {:?}", rows[0]);
        assert_eq!(
            harness.last_request_line(),
            format!("PATCH {}", path(FIRST))
        );
        assert!(saved.borrow().is_none(), "the request is still held");

        release.send(()).unwrap();
        harness.pump();
        let answered = saved.borrow_mut().take().unwrap().unwrap();
        assert!(changed(&answered), "{change:?}: {answered:?}");
    }
}

#[test]
fn a_refused_edit_puts_the_row_back() {
    let mut harness = connected();
    harness
        .http
        .route_method("PATCH", &path(FIRST), json(403, r#"{"detail":"no"}"#));
    let release = harness.http.hold(&path(FIRST));
    harness.events.take();
    let saved = start_edit(
        &mut harness,
        FIRST,
        SessionChange::Title {
            title: "New".into(),
        },
    );
    assert_eq!(shown(&harness.events.take())[0].title, "New");

    release.send(()).unwrap();
    harness.pump();
    let error = saved.borrow_mut().take().unwrap().unwrap_err();
    assert_eq!(kind(&error), SessionErrorKind::ReadOnly);
    assert_eq!(
        shown(&harness.events.take())[0].title,
        "fixture delete session"
    );
}

#[test]
fn a_delete_and_a_leave_hide_the_row_before_the_server_answers() {
    let mut harness = connected();

    // A refused delete brings the row back.
    harness
        .http
        .route_method("DELETE", &path(FIRST), json(403, r#"{"detail":"no"}"#));
    let release = harness.http.hold(&path(FIRST));
    harness.events.take();
    let core = harness.core.clone();
    let deleted = harness.start(async move { core.delete_session(FIRST.into()).await });
    assert_eq!(
        list_changes(&harness.events.take()),
        [Err(vec![FIRST.to_owned()])]
    );
    assert_eq!(
        harness.last_request_line(),
        format!("DELETE {}", path(FIRST))
    );
    assert!(deleted.borrow().is_none(), "the request is still held");
    release.send(()).unwrap();
    harness.pump();
    assert!(deleted.borrow_mut().take().unwrap().is_err());
    assert_eq!(shown(&harness.events.take())[0].id, FIRST);

    // An accepted leave keeps it gone.
    let grant = format!("{}/permissions/local", path(SECOND));
    harness.http.route_method("DELETE", &grant, json(204, ""));
    let release = harness.http.hold(&grant);
    let core = harness.core.clone();
    let left = harness.start(async move { core.leave_session(SECOND.into()).await });
    assert_eq!(
        list_changes(&harness.events.take()),
        [Err(vec![SECOND.to_owned()])]
    );
    assert!(left.borrow().is_none(), "the request is still held");
    release.send(()).unwrap();
    harness.pump();
    left.borrow_mut().take().unwrap().unwrap();
    assert_eq!(
        list_changes(&harness.events.take()),
        [Err(vec![SECOND.to_owned()])]
    );
}

#[test]
fn edits_are_refused_while_the_updates_link_is_down_and_made_again_once_it_is_back() {
    let mut harness = connected();
    answers(&harness, FIRST, r#","title":"New""#);
    let rename = SessionChange::Title {
        title: "New".into(),
    };
    let (_, sink, _) = harness.sockets.last();
    sink.opened();
    harness.pump();

    // The socket drops before it proved healthy: the link is known down.
    sink.ended(SocketEnd::Failed {
        failure: ConnectionFailure::Offline {
            message: "no route".into(),
        },
    });
    harness.pump();
    harness.events.take();
    let requests = harness.http.lines().len();
    let refused = start_edit(&mut harness, FIRST, rename.clone());
    let error = refused.borrow_mut().take().unwrap().unwrap_err();
    assert_eq!(kind(&error), SessionErrorKind::Offline);
    assert_eq!(list_changes(&harness.events.take()), []);
    assert_eq!(harness.http.lines().len(), requests, "nothing was sent");

    // The next redial opens: edits go through again.
    let sockets = harness.sockets.count();
    harness.advance(60_000);
    assert!(
        harness.sockets.count() > sockets,
        "the socket was redialled"
    );
    let (_, sink, _) = harness.sockets.last();
    sink.opened();
    sink.message(SocketMessage::Text {
        text: r#"{"type":"snapshot","items":[]}"#.into(),
    });
    harness.pump();
    let saved = start_edit(&mut harness, FIRST, rename);
    assert_eq!(saved.borrow_mut().take().unwrap().unwrap().title, "New");
}
