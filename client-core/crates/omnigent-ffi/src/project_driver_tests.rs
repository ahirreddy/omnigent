//! The projects and open folders: read beside the list's first page, kept through reloads.

use std::sync::Arc;

use serde_json::{Value, json};

use super::{ProjectFolderPaging, project_folder_id};
use crate::connection::UrlPolicy;
use crate::engine::lock;
use crate::events::CoreEvent;
use crate::host::SocketMessage;
use crate::sessions::{ProjectSummary, SessionListChange, SessionListStatus};
use crate::sidebar::ProjectSortMode;
use crate::test_support::{Harness, json as respond};

fn row(id: &str) -> Value {
    json!({"id": id, "status": "idle", "created_at": 1, "updated_at": 1, "permission_level": 4})
}

fn list_of(rows: &[Value], has_more: bool) -> String {
    json!({
        "data": rows,
        "last_id": rows.last().map(|row| row["id"].clone()),
        "has_more": has_more,
    })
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

/// A local server with one project, Alpha, whose folder holds `f1` (not on the first page).
fn server() -> Harness {
    project_server(Harness::new(UrlPolicy::Development))
}

fn project_server(harness: Harness) -> Harness {
    harness.local_server();
    harness
        .http
        .route("/v1/sessions", respond(200, &list_of(&[row("a")], false)));
    harness.http.route(
        "/v1/sessions/projects",
        respond(200, r#"[{"id":"p1","name":"Alpha"}]"#),
    );
    harness.http.route(
        "/v1/projects/order",
        respond(
            200,
            r#"{"sort_mode":"manual","ordered_project_ids":["p1"]}"#,
        ),
    );
    harness.http.route_query(
        "/v1/sessions",
        "project",
        "Alpha",
        respond(200, &list_of(&[row("f1")], false)),
    );
    harness
}

fn connect(harness: &mut Harness) {
    let core = Arc::clone(&harness.core);
    harness
        .run(async move { core.connect("http://127.0.0.1:6767".into(), None).await })
        .unwrap();
}

/// Requests sent so far, as `path` or `path?project=…`.
fn sent(harness: &Harness) -> Vec<String> {
    lock(&harness.http.requests)
        .iter()
        .map(|request| {
            let url = url::Url::parse(&request.url).unwrap();
            let project = url
                .query_pairs()
                .find(|(name, _)| name == "project")
                .map(|(_, value)| format!("?project={value}"))
                .unwrap_or_default();
            format!("{}{project}", url.path())
        })
        .collect()
}

fn folders(events: &[CoreEvent]) -> Option<Vec<ProjectFolderPaging>> {
    events.iter().rev().find_map(|event| match event {
        CoreEvent::ProjectFoldersChanged { folders } => Some(folders.clone()),
        _ => None,
    })
}

fn last_reset(events: &[CoreEvent]) -> Option<Vec<String>> {
    events.iter().rev().find_map(|event| match event {
        CoreEvent::SessionListChanged {
            change: SessionListChange::Reset { sessions },
        } => Some(sessions.iter().map(|row| row.id.clone()).collect()),
        _ => None,
    })
}

fn loaded(folder: &str, has_more_after: bool) -> ProjectFolderPaging {
    ProjectFolderPaging {
        folder_id: folder.into(),
        is_loaded: true,
        has_more_after,
        is_loading: false,
    }
}

#[test]
fn the_projects_and_open_folders_load_beside_the_first_page() {
    let mut harness = server();
    harness.core.set_open_project_folders(vec!["p1".into()]);
    // The page waits; the projects, their order and then the open folder do not wait for it.
    let page = harness.http.hold("/v1/sessions");
    let projects = harness.http.hold("/v1/sessions/projects");
    connect(&mut harness);
    harness.pump();
    let before_projects = sent(&harness);
    assert!(
        before_projects.contains(&"/v1/projects/order".to_owned()),
        "the order is read beside the projects: {before_projects:?}"
    );
    projects.send(()).unwrap();
    harness.pump();
    assert!(sent(&harness).contains(&"/v1/sessions?project=Alpha".to_owned()));
    assert_eq!(harness.http.count("/v1/sidebar"), 0);
    assert_eq!(harness.http.count("/v1/sessions"), 3);
    assert_eq!(harness.http.count(PROJECTS_PATH), 1);
    assert_eq!(harness.http.count("/v1/projects/order"), 1);
    let events = harness.events.take();
    assert!(events.contains(&CoreEvent::ProjectsLoaded {
        projects: vec![alpha()],
        sort_mode: ProjectSortMode::Manual,
    }));
    assert_eq!(folders(&events), Some(vec![loaded("p1", false)]));
    // The folder's session is in the list before the first page is.
    assert!(events.iter().any(|event| matches!(
        event,
        CoreEvent::SessionListChanged {
            change: SessionListChange::Upsert { sessions }
        } if sessions.iter().any(|row| row.id == "f1")
    )));
    page.send(()).unwrap();
    harness.pump();
    assert_eq!(
        last_reset(&harness.events.take()),
        Some(vec!["a".into(), "f1".into()])
    );
}

#[test]
fn a_reload_keeps_an_open_folders_rows_and_reads_it_again_and_forgets_a_closed_one() {
    let mut harness = server();
    harness.core.set_open_project_folders(vec!["p1".into()]);
    connect(&mut harness);
    harness.pump();
    let folder_reads = |harness: &Harness| {
        sent(harness)
            .iter()
            .filter(|line| line.ends_with("?project=Alpha"))
            .count()
    };
    assert_eq!(folder_reads(&harness), 1);
    harness.events.take();

    let page = harness.http.hold("/v1/sessions");
    harness.core.refresh_sessions();
    harness.pump();
    assert_eq!(folder_reads(&harness), 2, "read again beside the page");
    page.send(()).unwrap();
    harness.pump();
    let events = harness.events.take();
    // Never shown as loading again, and its row never leaves.
    assert_eq!(folders(&events), None);
    assert_eq!(last_reset(&events), Some(vec!["a".into(), "f1".into()]));

    harness.core.set_open_project_folders(Vec::new());
    harness.core.refresh_sessions();
    harness.pump();
    let events = harness.events.take();
    assert_eq!(folder_reads(&harness), 2);
    assert_eq!(last_reset(&events), Some(vec!["a".into()]));
    assert_eq!(folders(&events), Some(Vec::new()));
}

#[test]
fn a_kept_folder_row_shows_as_it_stands_now_not_as_its_read_found_it() {
    let mut harness = server();
    harness.core.set_open_project_folders(vec!["p1".into()]);
    connect(&mut harness);
    harness.pump();
    // The socket says `f1` started a turn after its folder was read.
    let (_, sink, _) = harness.sockets.last();
    sink.opened();
    let mut running = row("f1");
    running["status"] = json!("running");
    running["updated_at"] = json!(5);
    for frame in [
        json!({"type": "snapshot", "items": []}),
        json!({"type": "changed", "items": [running]}),
    ] {
        sink.message(SocketMessage::Text {
            text: frame.to_string(),
        });
    }
    harness.pump();
    harness.events.take();
    // The reload's page lands first; the pins and the folder's own read wait.
    let page = harness.http.hold("/v1/sessions");
    let _pins = harness.http.hold("/v1/sessions");
    let _folder = harness.http.hold("/v1/sessions");
    harness.core.refresh_sessions();
    harness.pump();
    page.send(()).unwrap();
    harness.pump();
    let reset = harness
        .events
        .take()
        .into_iter()
        .find_map(|event| match event {
            CoreEvent::SessionListChanged {
                change: SessionListChange::Reset { sessions },
            } => Some(sessions),
            _ => None,
        });
    let kept = reset
        .unwrap()
        .into_iter()
        .find(|session| session.id == "f1")
        .unwrap();
    assert_eq!(kept.status, SessionListStatus::Running);
}

#[test]
fn show_more_reads_the_next_page_after_the_first() {
    let mut harness = server();
    harness.http.route_query(
        "/v1/sessions",
        "project",
        "Alpha",
        respond(200, &list_of(&[row("f1")], true)),
    );
    connect(&mut harness);
    harness.pump();
    harness.events.take();
    harness.core.load_project_folder(alpha(), false);
    harness.pump();
    assert_eq!(
        folders(&harness.events.take()),
        Some(vec![loaded("p1", true)])
    );
    // A view that asks for the first page again, as a folder opening does, reads nothing more.
    let reads = sent(&harness).len();
    harness.core.load_project_folder(alpha(), false);
    harness.pump();
    assert_eq!(sent(&harness).len(), reads);
    assert_eq!(harness.last_query("after"), None);
    assert_eq!(harness.last_query("limit").as_deref(), Some("20"));
    assert_eq!(harness.last_query("visibility").as_deref(), Some("mine"));

    harness.http.route_query(
        "/v1/sessions",
        "project",
        "Alpha",
        respond(200, &list_of(&[row("f2")], false)),
    );
    harness.core.load_project_folder(alpha(), true);
    harness.pump();
    assert_eq!(harness.last_query("after").as_deref(), Some("f1"));
    // Later pages are larger, so Show All Sessions reads a big folder in few round trips.
    assert_eq!(harness.last_query("limit").as_deref(), Some("100"));
    assert_eq!(
        folders(&harness.events.take()),
        Some(vec![loaded("p1", false)])
    );
    // Every member is loaded: nothing more is read.
    let reads = sent(&harness).len();
    harness.core.load_project_folder(alpha(), true);
    harness.pump();
    assert_eq!(sent(&harness).len(), reads);
}

#[test]
fn a_folder_that_cannot_be_read_says_so_for_that_folder() {
    let mut harness = server();
    harness.http.route_query(
        "/v1/sessions",
        "project",
        "Alpha",
        respond(500, r#"{"detail":"boom"}"#),
    );
    connect(&mut harness);
    harness.pump();
    harness.events.take();
    harness.core.load_project_folder(alpha(), false);
    harness.pump();
    let events = harness.events.take();
    assert!(
        events.iter().any(|event| matches!(
            event,
            CoreEvent::ProjectFolderFailed { folder_id, .. } if folder_id == "p1"
        )),
        "{events:?}"
    );
    let unloaded = ProjectFolderPaging {
        folder_id: "p1".into(),
        is_loaded: false,
        has_more_after: false,
        is_loading: false,
    };
    assert_eq!(folders(&events), Some(vec![unloaded]));
}

#[test]
fn projects_that_cannot_be_read_are_reported() {
    let mut harness = server();
    harness.http.route(
        "/v1/sessions/projects",
        respond(500, r#"{"detail":"boom"}"#),
    );
    connect(&mut harness);
    harness.pump();
    assert!(
        harness
            .events
            .take()
            .iter()
            .any(|event| matches!(event, CoreEvent::ProjectsFailed { .. }))
    );
}

#[test]
fn a_label_only_projects_folder_is_named_by_its_label() {
    assert_eq!(project_folder_id(alpha()), "p1");
    let label = ProjectSummary {
        id: None,
        name: "Beta".into(),
        icon: None,
        muted: false,
    };
    assert_eq!(project_folder_id(label), "label:Beta");
}

/// The `watch` frames the updates socket sent, as their ids.
fn watches(socket: &crate::test_support::FakeSocket) -> Vec<Vec<String>> {
    lock(&socket.sent)
        .iter()
        .filter_map(|text| serde_json::from_str::<Value>(text).ok())
        .filter(|frame| frame["type"] == "watch")
        .map(|frame| {
            let ids = frame["session_ids"].as_array().cloned().unwrap_or_default();
            ids.iter()
                .filter_map(|id| id.as_str().map(str::to_owned))
                .collect()
        })
        .collect()
}

#[test]
fn a_load_watches_its_page_pins_and_folders_in_one_watch() {
    let mut harness = server();
    harness.core.set_open_project_folders(vec!["p1".into()]);
    connect(&mut harness);
    let (_, sink, socket) = harness.sockets.last();
    sink.opened();
    harness.pump();
    // The page and the folder landed a moment apart; one watch names both.
    harness.advance(crate::engine::WATCH_COALESCE_MS);
    let sent = watches(&socket);
    let named: Vec<&Vec<String>> = sent.iter().filter(|ids| !ids.is_empty()).collect();
    assert_eq!(named.len(), 1, "{sent:?}");
    let mut ids = named[0].clone();
    ids.sort();
    assert_eq!(ids, ["a", "f1"]);
}

const PROJECTS_PATH: &str = "/v1/sessions/projects";

fn project_reads(harness: &Harness) -> usize {
    harness
        .http
        .paths()
        .iter()
        .filter(|path| *path == PROJECTS_PATH)
        .count()
}

fn project_events(events: &[CoreEvent]) -> Vec<(Vec<String>, ProjectSortMode)> {
    events
        .iter()
        .filter_map(|event| match event {
            CoreEvent::ProjectsLoaded {
                projects,
                sort_mode,
            } => Some((
                projects
                    .iter()
                    .map(|project| project.name.clone())
                    .collect(),
                *sort_mode,
            )),
            _ => None,
        })
        .collect()
}

#[test]
fn projects_created_on_another_replica_show_without_a_session_or_project_push() {
    let mut harness = server();
    connect(&mut harness);
    harness.pump();
    let reads = project_reads(&harness);
    harness.events.take();
    harness.advance(super::PROJECT_POLL_INTERVAL_MS - 1);
    harness.core.refresh_sessions();
    harness.pump();
    assert_eq!(project_reads(&harness), reads);
    harness.http.route(
        PROJECTS_PATH,
        respond(200, r#"[{"id":"p2","name":"Beta"}]"#),
    );
    harness.advance(1);
    assert_eq!(project_reads(&harness), reads + 1);
    assert_eq!(
        project_events(&harness.events.take()),
        [(vec![String::from("Beta")], ProjectSortMode::Manual)]
    );
    harness.advance(super::PROJECT_POLL_INTERVAL_MS);
    assert_eq!(project_reads(&harness), reads + 2);
    assert_eq!(project_events(&harness.events.take()), []);
    harness.http.route(
        "/v1/projects/order",
        respond(
            200,
            r#"{"sort_mode":"alphabetical","ordered_project_ids":[]}"#,
        ),
    );
    harness.advance(super::PROJECT_POLL_INTERVAL_MS);
    assert_eq!(
        project_events(&harness.events.take()),
        [(vec![String::from("Beta")], ProjectSortMode::Alphabetical)]
    );
}

#[test]
fn failed_project_polls_preserve_the_list_and_retry_until_disconnected() {
    let mut harness = server();
    connect(&mut harness);
    harness.pump();
    harness.events.take();
    harness
        .http
        .route(PROJECTS_PATH, respond(503, r#"{"detail":"offline"}"#));
    harness.advance(super::PROJECT_POLL_INTERVAL_MS);
    let events = harness.events.take();
    assert!(!events.iter().any(|event| matches!(
        event,
        CoreEvent::ProjectsFailed { .. } | CoreEvent::ProjectsLoaded { .. }
    )));
    harness.http.route(PROJECTS_PATH, respond(200, "[]"));
    harness.advance(super::PROJECT_POLL_INTERVAL_MS);
    assert_eq!(
        project_events(&harness.events.take()),
        [(Vec::new(), ProjectSortMode::Manual)]
    );
    harness.core.disconnect();
    harness.pump();
    let reads = project_reads(&harness);
    harness.advance(2 * super::PROJECT_POLL_INTERVAL_MS);
    assert_eq!(project_reads(&harness), reads);
}

#[test]
fn a_project_push_supersedes_a_slow_poll_and_the_stale_reply_cannot_rearm_it() {
    let mut harness = server();
    connect(&mut harness);
    harness.pump();
    let (_, sink, _) = harness.sockets.last();
    sink.opened();
    sink.message(SocketMessage::Text {
        text: json!({"type":"snapshot", "items":[]}).to_string(),
    });
    harness.pump();
    let held = harness.http.hold(PROJECTS_PATH);
    let reads = project_reads(&harness);
    for _ in 0..6 {
        harness.advance(super::PROJECT_POLL_INTERVAL_MS / 2);
        sink.message(SocketMessage::Text {
            text: json!({"type":"heartbeat"}).to_string(),
        });
        harness.pump();
    }
    assert_eq!(
        project_reads(&harness),
        reads + 1,
        "only one poll in flight"
    );
    harness.events.take();
    harness
        .http
        .route(PROJECTS_PATH, respond(200, r#"[{"id":"p2","name":"New"}]"#));
    sink.message(SocketMessage::Text {
        text: json!({"type":"projects_changed"}).to_string(),
    });
    harness.pump();
    assert_eq!(
        project_events(&harness.events.take()),
        [(vec![String::from("New")], ProjectSortMode::Manual)]
    );
    harness
        .http
        .route(PROJECTS_PATH, respond(200, r#"[{"id":"p1","name":"Old"}]"#));
    held.send(()).unwrap();
    harness.pump();
    assert_eq!(project_events(&harness.events.take()), []);
    let reads = project_reads(&harness);
    harness.advance(super::PROJECT_POLL_INTERVAL_MS);
    assert_eq!(project_reads(&harness), reads + 1);
}

#[test]
fn an_old_accounts_in_flight_project_poll_cannot_change_the_new_sidebar() {
    let mut harness = server();
    connect(&mut harness);
    harness.pump();
    let held = harness.http.hold(PROJECTS_PATH);
    harness.advance(super::PROJECT_POLL_INTERVAL_MS);
    harness.core.disconnect();
    harness.pump();
    harness.http.route(
        "/.well-known/omnigent.json",
        respond(200, r#"{"manifest_version":1,"auth":{"mode":"accounts"}}"#),
    );
    harness.http.route(
        "/v1/info",
        respond(
            200,
            r#"{"single_user":false,"accounts_enabled":true,"login_url":"/login"}"#,
        ),
    );
    harness.http.route(
        "/auth/login",
        respond(
            200,
            r#"{"token":"tok-reader","expires_in":3600,"user":{"id":"reader"}}"#,
        ),
    );
    harness
        .http
        .route("/v1/me", respond(200, r#"{"user_id":"reader"}"#));
    harness.http.route(
        PROJECTS_PATH,
        respond(200, r#"[{"id":"p2","name":"Reader"}]"#),
    );
    harness.events.take();
    connect(&mut harness);
    let core = Arc::clone(&harness.core);
    let viewer = harness
        .run(async move {
            core.sign_in_with_password("reader".into(), "pw".into())
                .await
        })
        .unwrap();
    assert_eq!(viewer.user_id, "reader");
    harness.pump();
    assert_eq!(
        project_events(&harness.events.take()),
        [(vec![String::from("Reader")], ProjectSortMode::Manual)]
    );
    harness
        .http
        .route(PROJECTS_PATH, respond(500, r#"{"detail":"old reply"}"#));
    held.send(()).unwrap();
    harness.pump();
    let late = harness.events.take();
    assert!(!late.iter().any(|event| matches!(
        event,
        CoreEvent::ProjectsFailed { .. } | CoreEvent::ProjectsLoaded { .. }
    )));
}

fn snapshot_server() -> Harness {
    let harness = server();
    harness.http.route(
        "/v1/info",
        respond(
            200,
            r#"{"single_user":true,"accounts_enabled":false,"sidebar_snapshot":true}"#,
        ),
    );
    harness
}

fn sidebar_snapshot(id: &str) -> String {
    let mut pin = row("pin");
    pin["labels"] = json!({"omnigent.pinned": "1"});
    json!({
        "sessions": {"data":[row(id)],"has_more":false},
        "pinned": {"data":[pin],"has_more":false},
        "projects":[{"id":"p1","name":"Renamed"}],
        "sort_mode":"manual",
        "folders":{"p1":{"data":[row("f1")],"last_id":"f1","has_more":true}}
    })
    .to_string()
}

#[test]
fn advertised_snapshot_replaces_five_sidebar_reads_including_a_cold_open_folder() {
    let mut harness = snapshot_server();
    harness.core.set_open_project_folders(vec!["p1".into()]);
    harness.http.route_query(
        "/v1/sidebar",
        "folder",
        "p1",
        respond(200, &sidebar_snapshot("a")),
    );
    connect(&mut harness);
    harness.pump();
    let requests = &harness.http;
    assert_eq!(requests.count("/v1/sidebar"), 1);
    assert_eq!(requests.count("/v1/sessions"), 0);
    assert_eq!(requests.count(PROJECTS_PATH), 0);
    assert_eq!(requests.count("/v1/projects/order"), 0);
    let events = harness.events.take();
    assert_eq!(
        last_reset(&events),
        Some(vec!["a".into(), "pin".into(), "f1".into()])
    );
    assert_eq!(folders(&events), Some(vec![loaded("p1", true)]));
    assert_eq!(
        project_events(&events),
        vec![(vec!["Renamed".to_owned()], ProjectSortMode::Manual)]
    );
}

#[test]
fn missing_snapshot_on_a_mixed_version_server_falls_back_once() {
    let mut harness = snapshot_server();
    harness.core.set_open_project_folders(vec!["p1".into()]);
    connect(&mut harness);
    harness.pump();
    assert_eq!(harness.http.count("/v1/sidebar"), 1);
    assert_eq!(harness.http.count("/v1/sessions"), 3);
    assert_eq!(harness.http.count(PROJECTS_PATH), 1);
    assert_eq!(harness.http.count("/v1/projects/order"), 1);
    assert_eq!(
        folders(&harness.events.take()),
        Some(vec![loaded("p1", false)])
    );
}

#[test]
fn switching_servers_while_a_snapshot_is_pending_ignores_its_rows_and_folder_names() {
    let mut harness = snapshot_server();
    harness
        .core
        .set_open_project_folders(vec!["p1".into(), "label:Private".into()]);
    let stale = harness.http.hold("/v1/sidebar");
    harness.http.route_query(
        "/v1/sidebar",
        "folder",
        "p1",
        respond(200, &sidebar_snapshot("stale")),
    );
    connect(&mut harness);
    harness.pump();
    harness.http.route(
        "/v1/sidebar",
        respond(
            200,
            &json!({
                "sessions": {"data": [row("new")], "has_more": false},
                "pinned": {"data": [], "has_more": false},
                "projects": [], "sort_mode": "alphabetical", "folders": {}
            })
            .to_string(),
        ),
    );
    let core = Arc::clone(&harness.core);
    harness
        .run(async move { core.connect("http://127.0.0.1:6768".into(), None).await })
        .unwrap();
    harness.pump();
    assert_eq!(last_reset(&harness.events.take()), Some(vec!["new".into()]));
    let requests = lock(&harness.http.requests);
    let second = requests
        .iter()
        .find(|r| r.url.contains(":6768/v1/sidebar"))
        .unwrap();
    assert!(!second.url.contains("folder="));
    assert!(requests.iter().all(|r| !r.url.contains("Private")));
    drop(requests);
    stale.send(()).unwrap();
    harness.pump();
    assert!(last_reset(&harness.events.take()).is_none());
}

#[test]
fn closing_a_folder_during_first_paint_leaves_its_rows_out_of_the_sidebar() {
    let mut harness = snapshot_server();
    harness.core.set_open_project_folders(vec!["p1".into()]);
    harness
        .http
        .route("/v1/sidebar", respond(200, &sidebar_snapshot("a")));
    let gate = harness.http.hold("/v1/sidebar");
    connect(&mut harness);
    harness.pump();
    harness.core.set_open_project_folders(vec![]);
    harness.pump();
    gate.send(()).unwrap();
    harness.pump();
    assert_eq!(
        last_reset(&harness.events.take()),
        Some(vec!["a".into(), "pin".into()])
    );
    assert_eq!(harness.http.count("/v1/sessions"), 0);
}

#[test]
fn a_watch_recheck_never_resaves_revoked_folder_rows_or_pins() {
    use crate::test_support::TempFolder;
    use std::sync::atomic::Ordering;
    let folder = TempFolder::new("revoked-folder");
    let mut first = project_server(Harness::with_cache(&folder.0));
    first.core.set_open_project_folders(vec!["p1".into()]);
    let mut pin = row("pinned");
    pin["labels"] = json!({"omnigent.pinned": "1"});
    first.http.route_query(
        "/v1/sessions",
        "pinned",
        "true",
        respond(200, &list_of(&[pin], false)),
    );
    connect(&mut first);
    let (_, sink, socket) = first.sockets.last();
    sink.opened();
    sink.message(SocketMessage::Text {
        text: json!({"type":"snapshot", "items":[]}).to_string(),
    });
    first.advance(crate::engine::WATCH_COALESCE_MS);
    let watch: Value = serde_json::from_str(lock(&socket.sent).last().unwrap()).unwrap();
    let ids = watch["session_ids"].as_array().unwrap();
    assert!(ids.contains(&json!("f1")) && ids.contains(&json!("pinned")));
    first.events.take();
    first.http.route(
        "/v1/sessions",
        respond(200, &list_of(&[row("allowed")], false)),
    );
    first
        .http
        .route_query("/v1/sessions", "project", "Alpha", respond(503, "{}"));
    first
        .http
        .route_query("/v1/sessions", "pinned", "true", respond(503, "{}"));
    sink.message(SocketMessage::Text {
        text: json!({
            "type":"removed", "ids":["a","f1","pinned"]
        })
        .to_string(),
    });
    first.pump();
    assert_eq!(
        last_reset(&first.events.take()),
        Some(vec!["allowed".into()])
    );
    first.core.flush_message_cache();
    drop(first);

    let mut offline = Harness::with_cache(&folder.0);
    offline.http.offline.store(true, Ordering::SeqCst);
    assert!(
        offline
            .call(|core| async move { core.connect("http://127.0.0.1:6767".into(), None).await })
            .is_err()
    );
    assert_eq!(
        last_reset(&offline.events.take()),
        Some(vec!["allowed".into()])
    );
}
