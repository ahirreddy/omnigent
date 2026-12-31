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
    SidebarVisibility,
};
use crate::test_support::{
    Harness, LOCAL_SERVER, asserts, call, chk, connected, envelope_response, eqs, events_of,
    has_event, json, list_json, offline_failure, resets, row_json,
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
    events_of! { events, CoreEvent::SessionListPagingChanged { has_more, is_loading } => (*has_more, *is_loading) }
}

fn project_server() -> Harness {
    let h = Harness::new(UrlPolicy::Development);
    h.route_project_server();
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
    h.http.ok("/v1/sessions", &first);
    h.connect_to(LOCAL_SERVER).unwrap();
    assert_eq!(paging(&h.events.take()), [(true, false)]);

    h.http
        .route("/v1/sessions", json(500, r#"{"detail":"boom"}"#));
    h.core.load_more_sessions();
    h.pump();
    let err_ev = h.events.take();
    eqs! { paging(&err_ev) => [(true, true), (true, false)]; }
    assert!(has_event! { err_ev, CoreEvent::Error { scope: ErrorScope::SessionList, .. } });

    h.http.ok("/v1/sessions", &second);
    h.core.load_more_sessions();
    h.pump();
    eqs! { (paging(&h.events.take()), h.last_query("after").as_deref()) => (vec![(true, true), (false, false)], rows[1]["id"].as_str()); }

    h.http.ok("/v1/sessions", &first);
    h.core.set_sidebar_shows_archived(true);
    h.pump();
    assert_eq!(h.last_query("include_archived").as_deref(), Some("true"));

    let mut ph = Harness::new(UrlPolicy::Development);
    ph.local_server();
    ph.http.ok(
        "/v1/sessions",
        &list_json(&[row_json("a", false), row_json("b", true)], true),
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
    eqs! { resets(&ph.events.take()).pop() => Some(vec!["a".into(), "b".into(), "old".into()]); }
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
    asserts! {
        ev.contains(&CoreEvent::ProjectsLoaded { projects: vec![alpha()], sort_mode: ProjectSortMode::Manual });
        ev.contains(&CoreEvent::ProjectFoldersChanged { folders: vec![ProjectFolderPaging { folder_id: "p1".into(), is_loaded: true, has_more_after: false, is_loading: false }] });
    }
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
                .into_iter()
                .flatten()
                .filter_map(|v| v.as_str().map(str::to_owned))
                .collect::<Vec<_>>()
        })
        .filter(|ids| !ids.is_empty())
        .collect();
    let mut ids = named[0].clone();
    ids.sort();
    eqs! { (named.len(), ids.as_slice()) => (1, &["a".to_owned(), "f1".to_owned()][..]); }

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
    eqs! { (h2.last_query("after").as_deref(), h2.last_query("limit").as_deref()) => (Some("f1"), Some("100")); }

    let mut snap = project_server();
    snap.http.ok(
        "/v1/info",
        r#"{"single_user":true,"accounts_enabled":false,"sidebar_snapshot":true}"#,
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
    eqs! {
        (snap.http.count("/v1/sidebar"), snap.http.count("/v1/sessions")) => (1, 0);
        resets(&snap.events.take()).pop() => Some(vec!["a".into(), "pin".into(), "f1".into()]);
    }
}

#[test]
fn optimistic_edits_rollback_delete_leave_and_offline_refusal() {
    let mut h = connected();
    let patch_path = format!("/v1/sessions/{FIRST}");
    let first_upsert = |events: &[CoreEvent]| -> SessionSummary {
        events_of! { events, CoreEvent::SessionListChanged { change: SessionListChange::Upsert { sessions } } => sessions[0].clone() }.remove(0)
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
    chk! { pending.borrow_mut().take().unwrap().unwrap_err() => CoreError::Session { kind: SessionErrorKind::ReadOnly, .. }; }
    assert_eq!(first_upsert(&h.events.take()).title, "New");

    h.http
        .route_method("DELETE", &patch_path, json(403, r#"{"detail":"no"}"#));
    let gate = h.http.hold(&patch_path);
    h.events.take();
    let del = h.start({
        let c = h.core.clone();
        async move { c.delete_session(FIRST.into()).await }
    });
    assert!(
        has_event! { h.events.take(), CoreEvent::SessionListChanged { change: SessionListChange::Remove { ids } } if ids == &[FIRST] }
    );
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
    assert!(call! { h, c => c.leave_session(SECOND.into()).await }.is_ok());

    let (_, sink, _) = h.sockets.last();
    sink.opened();
    h.pump();
    sink.ended(SocketEnd::Failed {
        failure: offline_failure(),
    });
    h.pump();
    chk! {
        call! { h, c => c.edit_session(FIRST.into(), SessionChange::Title { title: "X".into() }).await }.unwrap_err()
            => CoreError::Session { kind: SessionErrorKind::Offline, .. };
    }
}

#[test]
fn sidebar_scope_visibility_and_unfiled_paging() {
    let mut h = Harness::new(UrlPolicy::Development);
    h.local_server();
    h.http
        .ok("/v1/sessions", &list_json(&[row_json("proj_1", false)], true));
    h.http.route_query(
        "/v1/sessions",
        "project",
        "",
        json(200, &list_json(&[row_json("unfiled_1", false)], false)),
    );
    h.core
        .set_sidebar_list_scope(SidebarVisibility::All, true);
    h.connect_to(LOCAL_SERVER).unwrap();
    // Main page had has_more=true, but the unfiled probe found all unfiled sessions with has_more=false.
    let ev = h.events.take();
    assert!(!paging(&ev).contains(&(true, false)));

    // Turning unfiled_only off (e.g. grouping by status) exposes the main list's has_more immediately.
    h.core
        .set_sidebar_list_scope(SidebarVisibility::All, false);
    h.pump();
    assert_eq!(paging(&h.events.take()), [(true, false)]);

    // Switching visibility sends the exact server-side visibility parameter.
    let has_query = |harness: &Harness, key: &str, val: &str| {
        lock(&harness.http.requests).iter().rev().take(3).any(|req| {
            url::Url::parse(&req.url)
                .unwrap()
                .query_pairs()
                .any(|(k, v)| k == key && v == val)
        })
    };
    h.http.route_query(
        "/v1/sessions",
        "visibility",
        "mine",
        json(200, &list_json(&[row_json("mine_1", false)], false)),
    );
    h.core
        .set_sidebar_list_scope(SidebarVisibility::Mine, true);
    h.pump();
    assert!(has_query(&h, "visibility", "mine"));
    assert_eq!(paging(&h.events.take()), vec![(false, false)]);

    h.http.route_query(
        "/v1/sessions",
        "visibility",
        "shared",
        json(200, &list_json(&[row_json("shared_1", false)], false)),
    );
    h.core
        .set_sidebar_list_scope(SidebarVisibility::Shared, false);
    h.pump();
    assert!(has_query(&h, "visibility", "shared"));

    h.http.route_query(
        "/v1/sessions",
        "visibility",
        "archived",
        json(200, &list_json(&[row_json("arch_1", false)], false)),
    );
    h.core
        .set_sidebar_list_scope(SidebarVisibility::Archived, false);
    h.pump();
    assert!(has_query(&h, "visibility", "archived"));

    // Unfiled paging with more unfiled rows paginates via project="" and clears has_more at the end.
    let mut u = Harness::new(UrlPolicy::Development);
    u.local_server();
    u.http
        .ok("/v1/sessions", &list_json(&[row_json("proj_1", false)], true));
    u.http.route_query(
        "/v1/sessions",
        "project",
        "",
        json(200, &list_json(&[row_json("unfiled_1", false)], true)),
    );
    u.core
        .set_sidebar_list_scope(SidebarVisibility::All, true);
    u.connect_to(LOCAL_SERVER).unwrap();
    assert_eq!(paging(&u.events.take()).last().copied(), Some((true, false)));

    u.http.route_query(
        "/v1/sessions",
        "project",
        "",
        json(200, &list_json(&[row_json("unfiled_2", false)], false)),
    );
    u.core.load_more_sessions();
    u.pump();
    eqs! {
        (u.last_query("after").as_deref(), u.last_query("project").as_deref(), paging(&u.events.take()))
            => (Some("unfiled_1"), Some(""), vec![(true, true), (false, false)]);
    }

    // Empty page followed by final page auto-skips empty side-chat-only pages so Load more resolves cleanly.
    let mut e = Harness::new(UrlPolicy::Development);
    e.local_server();
    e.http
        .ok("/v1/sessions", &list_json(&[row_json("s1", false)], true));
    e.connect_to(LOCAL_SERVER).unwrap();
    e.events.take();
    e.http.route_query(
        "/v1/sessions",
        "after",
        "s1",
        json(200, r#"{"data":[],"last_id":"side_chat_1","has_more":true}"#),
    );
    e.http.route_query(
        "/v1/sessions",
        "after",
        "side_chat_1",
        json(200, r#"{"data":[],"has_more":false}"#),
    );
    e.core.load_more_sessions();
    e.pump();
    eqs! { (e.last_query("after").as_deref(), paging(&e.events.take())) => (Some("side_chat_1"), vec![(true, true), (false, false)]); }
}
