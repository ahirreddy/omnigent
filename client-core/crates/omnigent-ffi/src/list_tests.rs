//! Session list paging, archived toggle, pins, project folders, sidebar snapshot, and optimistic edits.

#![allow(
    clippy::too_many_lines,
    reason = "end-to-end sidebar and optimistic edit journeys check ordering in one flow"
)]

use serde_json::{Value, json as jv};

use crate::connection::UrlPolicy;
use crate::engine::{WATCH_COALESCE_MS, lock};
use crate::errors::{CoreError, SessionErrorKind};
use crate::events::{CoreEvent, ErrorScope};
use crate::host::SocketEnd;
use crate::project_driver::ProjectFolderPaging;
use crate::sessions::{
    ProjectSortMode, ProjectSummary, SessionChange, SessionListChange, SessionSummary,
};
use crate::test_support::{
    Harness, LOCAL_SERVER, connected, envelope_response, json, list_json, offline_failure, resets,
    row_json,
};

const FIRST: &str = "1a96db016a85409ab884278d2ab31dfc";
const SECOND: &str = "e4c1ef06c8b844a6bb414db5efe0df7e";

fn alpha() -> ProjectSummary {
    ProjectSummary {
        id: Some("p1".into()),
        name: "Alpha".into(),
        icon: None,
        muted: false,
    }
}

fn paging(events: &[CoreEvent]) -> Vec<(bool, bool)> {
    events
        .iter()
        .filter_map(|e| match e {
            CoreEvent::SessionListPagingChanged {
                has_more,
                is_loading,
            } => Some((*has_more, *is_loading)),
            _ => None,
        })
        .collect()
}

fn project_server() -> Harness {
    let h = Harness::new(UrlPolicy::Development);
    h.local_server();
    h.http.route(
        "/v1/sessions",
        json(200, &list_json(&[row_json("a", false)], false)),
    );
    h.http.route(
        "/v1/sessions/projects",
        json(200, r#"[{"id":"p1","name":"Alpha"}]"#),
    );
    h.http.route(
        "/v1/projects/order",
        json(
            200,
            r#"{"sort_mode":"manual","ordered_project_ids":["p1"]}"#,
        ),
    );
    h.http.route_query(
        "/v1/sessions",
        "project",
        "Alpha",
        json(200, &list_json(&[row_json("f1", false)], false)),
    );
    h
}

#[test]
fn list_paging_archived_toggle_and_pins() {
    let recorded: Value =
        serde_json::from_str(&envelope_response("sessions/recorded-sessions-list.json")).unwrap();
    let rows = recorded["data"].as_array().unwrap();
    let (first, second) = (list_json(&rows[..2], true), list_json(&rows[2..], false));

    let mut h = Harness::new(UrlPolicy::Development);
    h.local_server();
    h.http.route("/v1/sessions", json(200, &first));
    h.connect_to(LOCAL_SERVER).unwrap();
    assert_eq!(paging(&h.events.take()), [(true, false)]);

    h.http
        .route("/v1/sessions", json(500, r#"{"detail":"boom"}"#));
    h.core.load_more_sessions();
    h.pump();
    let err_ev = h.events.take();
    assert_eq!(paging(&err_ev), [(true, true), (true, false)]);
    assert!(err_ev.iter().any(|e| matches!(
        e,
        CoreEvent::Error {
            scope: ErrorScope::SessionList,
            ..
        }
    )));

    h.http.route("/v1/sessions", json(200, &second));
    h.core.load_more_sessions();
    h.pump();
    assert_eq!(
        (paging(&h.events.take()), h.last_query("after").as_deref()),
        (vec![(true, true), (false, false)], rows[1]["id"].as_str())
    );

    h.http.route("/v1/sessions", json(200, &first));
    h.core.set_sidebar_shows_archived(true);
    h.pump();
    assert_eq!(h.last_query("include_archived").as_deref(), Some("true"));

    let mut ph = Harness::new(UrlPolicy::Development);
    ph.local_server();
    ph.http.route(
        "/v1/sessions",
        json(
            200,
            &list_json(&[row_json("a", false), row_json("b", true)], true),
        ),
    );
    ph.http.route_query(
        "/v1/sessions",
        "pinned",
        "true",
        json(
            200,
            &list_json(&[row_json("b", true), row_json("old", true)], false),
        ),
    );
    let gate = ph.http.hold("/v1/sessions");
    ph.connect_to(LOCAL_SERVER).unwrap();
    ph.pump();
    ph.events.take();
    gate.send(()).unwrap();
    ph.pump();
    assert_eq!(
        resets(&ph.events.take()).pop(),
        Some(vec!["a".into(), "b".into(), "old".into()])
    );
}

#[test]
fn projects_folders_coalesced_watch_and_sidebar_snapshot() {
    let mut h = project_server();
    h.core.set_open_project_folders(vec!["p1".into()]);
    let page = h.http.hold("/v1/sessions");
    let projects = h.http.hold("/v1/sessions/projects");
    h.connect_to(LOCAL_SERVER).unwrap();
    let (_, sink, socket) = h.sockets.last();
    sink.opened();
    h.pump();
    projects.send(()).unwrap();
    h.pump();
    let ev = h.events.take();
    assert!(ev.contains(&CoreEvent::ProjectsLoaded {
        projects: vec![alpha()],
        sort_mode: ProjectSortMode::Manual
    }));
    assert!(ev.contains(&CoreEvent::ProjectFoldersChanged {
        folders: vec![ProjectFolderPaging {
            folder_id: "p1".into(),
            is_loaded: true,
            has_more_after: false,
            is_loading: false
        }]
    }));
    page.send(()).unwrap();
    h.pump();
    assert_eq!(
        resets(&h.events.take()).pop(),
        Some(vec!["a".into(), "f1".into()])
    );
    h.advance(WATCH_COALESCE_MS);
    let named: Vec<Vec<String>> = lock(&socket.sent)
        .iter()
        .filter_map(|t| serde_json::from_str::<Value>(t).ok())
        .filter(|f| f["type"] == "watch")
        .map(|f| {
            f["session_ids"]
                .as_array()
                .cloned()
                .unwrap_or_default()
                .into_iter()
                .filter_map(|v| v.as_str().map(str::to_owned))
                .collect::<Vec<_>>()
        })
        .filter(|ids| !ids.is_empty())
        .collect();
    let mut ids = named[0].clone();
    ids.sort();
    assert_eq!(
        (named.len(), ids.as_slice()),
        (1, &["a".to_owned(), "f1".to_owned()][..])
    );

    let mut h2 = project_server();
    h2.http.route_query(
        "/v1/sessions",
        "project",
        "Alpha",
        json(200, &list_json(&[row_json("f1", false)], true)),
    );
    h2.connect_to(LOCAL_SERVER).unwrap();
    h2.pump();
    h2.core.load_project_folder(alpha(), false);
    h2.pump();
    h2.http.route_query(
        "/v1/sessions",
        "project",
        "Alpha",
        json(200, &list_json(&[row_json("f2", false)], false)),
    );
    h2.core.load_project_folder(alpha(), true);
    h2.pump();
    assert_eq!(
        (
            h2.last_query("after").as_deref(),
            h2.last_query("limit").as_deref()
        ),
        (Some("f1"), Some("100"))
    );

    let mut snap = project_server();
    snap.http.route(
        "/v1/info",
        json(
            200,
            r#"{"single_user":true,"accounts_enabled":false,"sidebar_snapshot":true}"#,
        ),
    );
    snap.core.set_open_project_folders(vec!["p1".into()]);
    snap.http.route_query(
        "/v1/sidebar",
        "folder",
        "p1",
        json(
            200,
            &jv!({
                "sessions": {"data":[row_json("a", false)],"has_more":false},
                "pinned": {"data":[row_json("pin", true)],"has_more":false},
                "projects":[{"id":"p1","name":"Renamed"}],
                "sort_mode":"manual",
                "folders":{"p1":{"data":[row_json("f1", false)],"last_id":"f1","has_more":true}}
            })
            .to_string(),
        ),
    );
    snap.connect_to(LOCAL_SERVER).unwrap();
    snap.pump();
    assert_eq!(
        (
            snap.http.count("/v1/sidebar"),
            snap.http.count("/v1/sessions")
        ),
        (1, 0)
    );
    assert_eq!(
        resets(&snap.events.take()).pop(),
        Some(vec!["a".into(), "pin".into(), "f1".into()])
    );
}

#[test]
fn optimistic_edits_rollback_delete_leave_and_offline_refusal() {
    let mut h = connected();
    let patch_path = format!("/v1/sessions/{FIRST}");
    let first_upsert = |events: &[CoreEvent]| -> SessionSummary {
        events
            .iter()
            .find_map(|e| match e {
                CoreEvent::SessionListChanged {
                    change: SessionListChange::Upsert { sessions },
                } => Some(sessions[0].clone()),
                _ => None,
            })
            .unwrap()
    };

    h.http.route_method("PATCH", &patch_path, json(200, &format!(r#"{{"id":"{FIRST}","status":"idle","created_at":1,"permission_level":4,"owner":"local","title":"New"}}"#)));
    let gate = h.http.hold(&patch_path);
    h.events.take();
    let pending = h.start({
        let c = h.core.clone();
        async move {
            c.edit_session(
                FIRST.into(),
                SessionChange::Title {
                    title: "New".into(),
                },
            )
            .await
        }
    });
    assert!(first_upsert(&h.events.take()).title == "New" && pending.borrow().is_none());
    gate.send(()).unwrap();
    h.pump();
    assert_eq!(pending.borrow_mut().take().unwrap().unwrap().title, "New");

    h.http
        .route_method("PATCH", &patch_path, json(403, r#"{"detail":"no"}"#));
    let gate = h.http.hold(&patch_path);
    h.events.take();
    let pending = h.start({
        let c = h.core.clone();
        async move {
            c.edit_session(
                FIRST.into(),
                SessionChange::Title {
                    title: "Bad".into(),
                },
            )
            .await
        }
    });
    assert_eq!(first_upsert(&h.events.take()).title, "Bad");
    gate.send(()).unwrap();
    h.pump();
    assert!(matches!(
        pending.borrow_mut().take().unwrap().unwrap_err(),
        CoreError::Session {
            kind: SessionErrorKind::ReadOnly,
            ..
        }
    ));
    assert_eq!(first_upsert(&h.events.take()).title, "New");

    h.http
        .route_method("DELETE", &patch_path, json(403, r#"{"detail":"no"}"#));
    let gate = h.http.hold(&patch_path);
    h.events.take();
    let del = h.start({
        let c = h.core.clone();
        async move { c.delete_session(FIRST.into()).await }
    });
    assert!(h.events.take().iter().any(|e| matches!(e, CoreEvent::SessionListChanged { change: SessionListChange::Remove { ids } } if ids == &[FIRST])));
    gate.send(()).unwrap();
    h.pump();
    assert!(
        del.borrow_mut().take().unwrap().is_err() && first_upsert(&h.events.take()).id == FIRST
    );

    h.http.route_method(
        "DELETE",
        &format!("/v1/sessions/{SECOND}/permissions/local"),
        json(204, ""),
    );
    assert!(
        h.call(|c| async move { c.leave_session(SECOND.into()).await })
            .is_ok()
    );

    let (_, sink, _) = h.sockets.last();
    sink.opened();
    h.pump();
    sink.ended(SocketEnd::Failed {
        failure: offline_failure(),
    });
    h.pump();
    assert!(matches!(
        h.call(|c| async move {
            c.edit_session(FIRST.into(), SessionChange::Title { title: "X".into() })
                .await
        })
        .unwrap_err(),
        CoreError::Session {
            kind: SessionErrorKind::Offline,
            ..
        }
    ));
}
