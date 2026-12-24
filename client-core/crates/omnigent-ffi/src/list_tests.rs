//! Session list paging, archived toggle, pins, project folders, sidebar snapshot, and optimistic edits.

#![allow(
    clippy::too_many_lines,
    reason = "end-to-end sidebar and optimistic edit journeys check ordering in one flow"
)]

use serde_json::{Value, json as jv};

use crate::connection::UrlPolicy;
use crate::engine::{WATCH_COALESCE_MS, lock};
use crate::errors::{CoreError, SessionErrorKind};
use crate::events::{ConnectionPhase, CoreEvent, ErrorScope};
use crate::host::{ConnectionFailure, SocketEnd, SocketMessage};
use crate::project_driver::ProjectFolderPaging;
use crate::sessions::{
    ProjectSortMode, ProjectSummary, SessionChange, SessionListChange, SessionSummary,
};
use crate::test_support::{Harness, LOCAL_SERVER, connected, envelope_response, json};

const FIRST: &str = "1a96db016a85409ab884278d2ab31dfc";
const SECOND: &str = "e4c1ef06c8b844a6bb414db5efe0df7e";

fn row(id: &str, pinned: bool) -> Value {
    let mut r =
        jv!({"id": id, "status": "idle", "created_at": 1, "updated_at": 1, "permission_level": 4});
    if pinned {
        r["labels"] = jv!({"omnigent.pinned": "1700000000000"});
    }
    r
}

fn list_of(rows: &[Value], has_more: bool) -> String {
    jv!({"data": rows, "last_id": rows.last().map(|r| r["id"].clone()), "has_more": has_more})
        .to_string()
}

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

fn is_pinned(url: &url::Url) -> bool {
    url.query_pairs().any(|(k, v)| k == "pinned" && v == "true")
}

fn list_queries(harness: &Harness, name: &str) -> Vec<Option<String>> {
    lock(&harness.http.requests)
        .iter()
        .filter_map(|r| {
            let url = url::Url::parse(&r.url).unwrap();
            (url.path() == "/v1/sessions" && !is_pinned(&url)).then(|| {
                url.query_pairs()
                    .find(|(k, _)| k == name)
                    .map(|(_, v)| v.into_owned())
            })
        })
        .collect()
}

fn last_reset(events: &[CoreEvent]) -> Option<Vec<String>> {
    events.iter().rev().find_map(|e| match e {
        CoreEvent::SessionListChanged {
            change: SessionListChange::Reset { sessions },
        } => Some(sessions.iter().map(|s| s.id.clone()).collect()),
        _ => None,
    })
}

fn folder_paging(events: &[CoreEvent]) -> Option<Vec<ProjectFolderPaging>> {
    events.iter().rev().find_map(|e| match e {
        CoreEvent::ProjectFoldersChanged { folders } => Some(folders.clone()),
        _ => None,
    })
}

fn project_server() -> Harness {
    let h = Harness::new(UrlPolicy::Development);
    h.local_server();
    h.http.route(
        "/v1/sessions",
        json(200, &list_of(&[row("a", false)], false)),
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
        json(200, &list_of(&[row("f1", false)], false)),
    );
    h
}

#[test]
fn list_paging_failure_retry_archived_toggle_and_pins() {
    let recorded: Value =
        serde_json::from_str(&envelope_response("sessions/recorded-sessions-list.json")).unwrap();
    let rows = recorded["data"].as_array().unwrap();
    let (first, second) = (list_of(&rows[..2], true), list_of(&rows[2..], false));
    let cursor = rows[1]["id"].as_str().unwrap().to_owned();

    let mut h = Harness::new(UrlPolicy::Development);
    h.local_server();
    h.http.route("/v1/sessions", json(200, &first));
    assert!(matches!(
        h.connect_to(LOCAL_SERVER).unwrap(),
        ConnectionPhase::Connected { .. }
    ));
    assert_eq!(paging(&h.events.take()), [(true, false)]);
    assert_eq!(
        list_queries(&h, "include_archived")
            .last()
            .cloned()
            .flatten(),
        None
    );

    // Failed load more reports error and retries cleanly.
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
    assert_eq!(paging(&h.events.take()), [(true, true), (false, false)]);
    assert_eq!(
        list_queries(&h, "after").last().cloned().flatten(),
        Some(cursor)
    );
    let reads = list_queries(&h, "after").len();
    h.core.load_more_sessions();
    h.pump();
    assert_eq!(list_queries(&h, "after").len(), reads);

    // Archived toggle reloads from first page and deduplicates no-op toggles.
    h.http.route("/v1/sessions", json(200, &first));
    h.core.set_sidebar_shows_archived(true);
    h.pump();
    assert_eq!(
        list_queries(&h, "include_archived")
            .last()
            .cloned()
            .flatten()
            .as_deref(),
        Some("true")
    );
    let count = h.http.list_reads();
    h.core.set_sidebar_shows_archived(true);
    h.pump();
    assert_eq!(h.http.list_reads(), count);
    h.core.set_sidebar_shows_archived(false);
    h.pump();
    assert_eq!(
        list_queries(&h, "include_archived")
            .last()
            .cloned()
            .flatten(),
        None
    );

    // Pins read in parallel with first page and merge into reset.
    let mut ph = Harness::new(UrlPolicy::Development);
    ph.local_server();
    ph.http.route(
        "/v1/sessions",
        json(200, &list_of(&[row("a", false), row("b", true)], true)),
    );
    ph.http.route_query(
        "/v1/sessions",
        "pinned",
        "true",
        json(200, &list_of(&[row("b", true), row("old", true)], false)),
    );
    let gate = ph.http.hold("/v1/sessions");
    ph.connect_to(LOCAL_SERVER).unwrap();
    ph.pump();
    assert_eq!(ph.http.list_reads(), 1);
    ph.events.take();
    gate.send(()).unwrap();
    ph.pump();
    assert_eq!(
        last_reset(&ph.events.take()),
        Some(vec!["a".into(), "b".into(), "old".into()])
    );
}

#[test]
fn projects_open_folders_show_more_coalesced_watch_and_sidebar_snapshot() {
    // Open folders load alongside projects and first page, then coalesce into one watch.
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
    assert_eq!(
        folder_paging(&ev),
        Some(vec![ProjectFolderPaging {
            folder_id: "p1".into(),
            is_loaded: true,
            has_more_after: false,
            is_loading: false
        }])
    );
    page.send(()).unwrap();
    h.pump();
    assert_eq!(
        last_reset(&h.events.take()),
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
    assert_eq!(named.len(), 1);
    let mut ids = named[0].clone();
    ids.sort();
    assert_eq!(ids, ["a", "f1"]);

    // Show-more reads next folder page with limit 100 and stops when exhausted.
    let mut h2 = project_server();
    h2.http.route_query(
        "/v1/sessions",
        "project",
        "Alpha",
        json(200, &list_of(&[row("f1", false)], true)),
    );
    h2.connect_to(LOCAL_SERVER).unwrap();
    h2.pump();
    h2.core.load_project_folder(alpha(), false);
    h2.pump();
    assert_eq!(h2.last_query("limit").as_deref(), Some("20"));
    h2.http.route_query(
        "/v1/sessions",
        "project",
        "Alpha",
        json(200, &list_of(&[row("f2", false)], false)),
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
    let before = h2.http.count("/v1/sessions");
    h2.core.load_project_folder(alpha(), true);
    h2.pump();
    assert_eq!(h2.http.count("/v1/sessions"), before);

    // Advertised /v1/sidebar snapshot replaces all separate sidebar reads.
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
                "sessions": {"data":[row("a", false)],"has_more":false},
                "pinned": {"data":[row("pin", true)],"has_more":false},
                "projects":[{"id":"p1","name":"Renamed"}],
                "sort_mode":"manual",
                "folders":{"p1":{"data":[row("f1", false)],"last_id":"f1","has_more":true}}
            })
            .to_string(),
        ),
    );
    snap.connect_to(LOCAL_SERVER).unwrap();
    snap.pump();
    assert_eq!(
        (
            snap.http.count("/v1/sidebar"),
            snap.http.count("/v1/sessions"),
            snap.http.count("/v1/sessions/projects")
        ),
        (1, 0, 0)
    );
    assert_eq!(
        last_reset(&snap.events.take()),
        Some(vec!["a".into(), "pin".into(), "f1".into()])
    );
}

#[test]
fn optimistic_edits_rollback_delete_leave_and_offline_refusal() {
    type Check = fn(&SessionSummary) -> bool;
    let mut h = connected();
    let patch_path = format!("/v1/sessions/{FIRST}");
    let cases: [(SessionChange, &str, Check); 4] = [
        (
            SessionChange::Title {
                title: "New".into(),
            },
            r#","title":"New""#,
            |r| r.title == "New",
        ),
        (
            SessionChange::Pinned { pinned: true },
            r#","labels":{"omnigent.pinned":"1800000000000"}"#,
            |r| r.is_pinned,
        ),
        (
            SessionChange::Project {
                project_id: Some("p1".into()),
            },
            r#","project_id":"p1""#,
            |r| r.project_id.as_deref() == Some("p1"),
        ),
        (
            SessionChange::Archived {
                archived: true,
                delete_worktree: false,
            },
            r#","archived":true"#,
            |r| r.is_archived,
        ),
    ];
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
    for (change, fields, check) in cases {
        let body = format!(
            r#"{{"id":"{FIRST}","status":"idle","created_at":1,"permission_level":4,"owner":"local"{fields}}}"#
        );
        h.http.route_method("PATCH", &patch_path, json(200, &body));
        let gate = h.http.hold(&patch_path);
        h.events.take();
        let pending = h.start({
            let c = h.core.clone();
            let ch = change.clone();
            async move { c.edit_session(FIRST.into(), ch).await }
        });
        assert!(check(&first_upsert(&h.events.take())));
        assert!(pending.borrow().is_none());
        gate.send(()).unwrap();
        h.pump();
        assert!(check(&pending.borrow_mut().take().unwrap().unwrap()));
    }

    // Refused edit rolls back title.
    let mut h2 = connected();
    h2.http
        .route_method("PATCH", &patch_path, json(403, r#"{"detail":"no"}"#));
    let gate = h2.http.hold(&patch_path);
    h2.events.take();
    let pending = h2.start({
        let c = h2.core.clone();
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
    assert_eq!(first_upsert(&h2.events.take()).title, "New");
    gate.send(()).unwrap();
    h2.pump();
    assert!(matches!(
        pending.borrow_mut().take().unwrap().unwrap_err(),
        CoreError::Session {
            kind: SessionErrorKind::ReadOnly,
            ..
        }
    ));
    assert_eq!(
        first_upsert(&h2.events.take()).title,
        "fixture delete session"
    );

    // Refused delete restores row; accepted leave keeps it removed.
    h2.http
        .route_method("DELETE", &patch_path, json(403, r#"{"detail":"no"}"#));
    let gate = h2.http.hold(&patch_path);
    h2.events.take();
    let del = h2.start({
        let c = h2.core.clone();
        async move { c.delete_session(FIRST.into()).await }
    });
    assert!(h2.events.take().iter().any(|e| matches!(e, CoreEvent::SessionListChanged { change: SessionListChange::Remove { ids } } if ids == &[FIRST])));
    gate.send(()).unwrap();
    h2.pump();
    assert!(del.borrow_mut().take().unwrap().is_err());
    assert_eq!(first_upsert(&h2.events.take()).id, FIRST);

    let grant = format!("/v1/sessions/{SECOND}/permissions/local");
    h2.http.route_method("DELETE", &grant, json(204, ""));
    assert!(
        h2.call(|c| async move { c.leave_session(SECOND.into()).await })
            .is_ok()
    );

    // Offline updates socket refuses edits until redialed.
    let (_, sink, _) = h2.sockets.last();
    sink.opened();
    h2.pump();
    sink.ended(SocketEnd::Failed {
        failure: ConnectionFailure::Offline {
            message: "down".into(),
        },
    });
    h2.pump();
    let err = h2
        .call(|c| async move {
            c.edit_session(FIRST.into(), SessionChange::Title { title: "X".into() })
                .await
        })
        .unwrap_err();
    assert!(matches!(
        err,
        CoreError::Session {
            kind: SessionErrorKind::Offline,
            ..
        }
    ));
    h2.advance(60_000);
    let (_, sink2, _) = h2.sockets.last();
    sink2.opened();
    sink2.message(SocketMessage::Text(
        r#"{"type":"snapshot","items":[]}"#.into(),
    ));
    h2.pump();
    h2.http.route_method("PATCH", &patch_path, json(200, &format!(r#"{{"id":"{FIRST}","status":"idle","created_at":1,"permission_level":4,"owner":"local","title":"Back"}}"#)));
    assert_eq!(
        h2.call(|c| async move {
            c.edit_session(
                FIRST.into(),
                SessionChange::Title {
                    title: "Back".into(),
                },
            )
            .await
        })
        .unwrap()
        .title,
        "Back"
    );
}
