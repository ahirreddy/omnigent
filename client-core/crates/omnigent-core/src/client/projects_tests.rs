//! Projects: dual-read list and membership, create, rename (with promotion), order, and delete.

use futures::executor::block_on;
use serde_json::{Value, json};

use super::super::SessionError;
use super::super::sessions::{SessionChange, SessionSummary};
use super::super::test_support::{
    Reply, RouteTransport, connected, lines_after_connect, path_of, query_value, record,
};
use super::{ProjectSummary, project_members};

fn project(id: Option<&str>, name: &str) -> ProjectSummary {
    ProjectSummary {
        id: id.map(str::to_owned),
        name: name.to_owned(),
        icon: None,
        muted: false,
    }
}

fn members_page(transport: &RouteTransport) {
    transport.respond(
        Some("GET"),
        "/v1/sessions",
        None,
        Reply::json(
            200,
            r#"{"data":[{"id":"m1","status":"idle","created_at":1}],"has_more":false}"#,
        ),
    );
}

#[test]
fn lists_projects_with_legacy_fallback_and_rejects_malformed() {
    let transport = RouteTransport::local();
    transport.ok("/v1/sessions/projects", r#"[{"id":"p1","name":"Alpha","icon":"🔥","muted":true},{"id":null,"name":"Legacy","muted":true}]"#);
    let projects = block_on(connected(transport).projects()).unwrap();
    assert_eq!(
        projects,
        [
            ProjectSummary {
                icon: Some("🔥".into()),
                muted: true,
                ..project(Some("p1"), "Alpha")
            },
            project(None, "Legacy")
        ]
    );
    assert_eq!(
        block_on(connected(RouteTransport::local()).projects()),
        Ok(Vec::new())
    );
    let bad = RouteTransport::local();
    bad.ok("/v1/sessions/projects", r#"{"data":[]}"#);
    assert!(matches!(
        block_on(connected(bad).projects()),
        Err(SessionError::MalformedResponse { .. })
    ));
}

#[test]
fn membership_is_dual_read_owner_only_and_follows_representative() {
    let root = SessionSummary {
        project_id: Some("p1".into()),
        ..SessionSummary::new("root", "Root", "")
    };
    let child = SessionSummary {
        family: Some(omnigent_protocol::sessions::SessionFamily {
            id: "root".into(),
            representative_id: Some("root".into()),
            representative_title: None,
            pinned: false,
            pinned_at: None,
        }),
        ..SessionSummary::new("child", "Child", "")
    };
    let by_label = SessionSummary {
        project_label: Some("Alpha".into()),
        owner: Some("me".into()),
        ..SessionSummary::new("b", "B", "")
    };
    let shared = SessionSummary {
        project_id: Some("p1".into()),
        owner: Some("someone".into()),
        ..SessionSummary::new("c", "C", "")
    };
    let members = project_members(
        &[project(Some("p1"), "Alpha"), project(None, "Other")],
        &[
            child,
            root,
            by_label,
            shared,
            SessionSummary::new("d", "D", ""),
        ],
        Some("me"),
    );
    assert_eq!(members, [vec!["child", "root", "b"], vec![]]);
}

#[test]
fn sessions_decode_project_fields_and_moving_clears_legacy_label() {
    let transport = RouteTransport::local();
    transport.ok("/v1/sessions", r#"{"data":[{"id":"a","status":"idle","created_at":7,"owner":"me","project_id":"p1","labels":{"omni_project":"Old"}}],"has_more":false}"#);
    transport.ok(
        "/v1/sessions/conv_a",
        r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":4}"#,
    );
    let core = connected(transport);
    let sessions = block_on(core.sessions()).unwrap();
    let s = &sessions[0];
    assert_eq!(
        (
            s.created_at,
            s.owner.as_deref(),
            s.project_id.as_deref(),
            s.project_label.as_deref()
        ),
        (7, Some("me"), Some("p1"), Some("Old"))
    );
    block_on(core.edit_session("conv_a", SessionChange::Project(Some("p1".into())))).unwrap();
    block_on(core.edit_session("conv_a", SessionChange::Project(None))).unwrap();
    assert_eq!(
        core.transport().write_bodies(),
        [
            json!({"project_id": "p1", "labels": {"omni_project": ""}}),
            json!({"project_id": "", "labels": {"omni_project": ""}})
        ]
    );
}

#[test]
fn create_validates_name_and_checks_acknowledgement() {
    let transport = RouteTransport::local();
    transport.enqueue(
        "POST",
        "/v1/projects",
        vec![
            Reply::json(201, r#"{"id":"p9","name":"New","config":{"icon":"⭐"}}"#),
            Reply::json(201, "[]"),
        ],
    );
    let core = connected(transport);
    for name in ["  ".to_owned(), "x".repeat(121)] {
        assert_eq!(
            block_on(core.create_project(&name)),
            Err(SessionError::InvalidTitle)
        );
    }
    let created = block_on(core.create_project(" New ")).unwrap();
    assert_eq!(
        (created.id.as_deref(), created.icon.as_deref()),
        (Some("p9"), Some("⭐"))
    );
    assert_eq!(core.transport().write_bodies(), [json!({"name": "New"})]);
    assert!(matches!(
        block_on(core.create_project("Alpha")),
        Err(SessionError::DeliveryUncertain { .. })
    ));
}

#[test]
#[allow(clippy::too_many_lines, reason = "consolidated scenario test")]
fn rename_promotes_label_patches_first_class_and_stops_on_cycles() {
    let transport = RouteTransport::local();
    members_page(&transport);
    transport.respond(
        Some("POST"),
        "/v1/projects",
        None,
        Reply::json(201, r#"{"id":"p2","name":"Renamed"}"#),
    );
    transport.respond(
        Some("PATCH"),
        "/v1/sessions/m1",
        None,
        Reply::json(200, r#"{"id":"m1","status":"idle","created_at":1}"#),
    );
    let core = connected(transport);
    assert_eq!(
        block_on(core.rename_project(&project(None, "Legacy"), "Renamed"))
            .unwrap()
            .id
            .as_deref(),
        Some("p2")
    );
    assert_eq!(
        core.transport().write_bodies(),
        [
            json!({"name": "Renamed"}),
            json!({"project_id": "p2", "labels": {"omni_project": ""}})
        ]
    );
    let list = core
        .transport()
        .taken()
        .into_iter()
        .find(|r| path_of(r) == "/v1/sessions")
        .unwrap();
    assert_eq!(query_value(&list, "project").as_deref(), Some("Legacy"));

    // First-class rename patches project and refiles across pages.
    let paged = RouteTransport::local();
    paged.enqueue(
        "GET",
        "/v1/sessions",
        vec![
            Reply::json(200, r#"{"data":[{"id":"m1","status":"idle","created_at":1}],"has_more":true,"last_id":"m1"}"#),
            Reply::json(200, r#"{"data":[{"id":"m2","status":"idle","created_at":1}],"has_more":false}"#),
        ],
    );
    paged.respond(
        Some("PATCH"),
        "/v1/projects/p1",
        None,
        Reply::json(200, r#"{"id":"p1","name":"New"}"#),
    );
    for id in ["m1", "m2"] {
        paged.respond(
            Some("PATCH"),
            &format!("/v1/sessions/{id}"),
            None,
            Reply::json(
                200,
                format!(r#"{{"id":"{id}","status":"idle","created_at":1}}"#),
            ),
        );
    }
    let core = connected(paged);
    assert_eq!(
        block_on(core.rename_project(&project(Some("p1"), "Old"), "New"))
            .unwrap()
            .name,
        "New"
    );
    assert_eq!(
        lines_after_connect(&core)
            .iter()
            .filter(|l| l.starts_with("PATCH"))
            .count(),
        3
    );

    // Cycling pagination cursors cannot loop forever.
    let cycling = RouteTransport::local();
    let page = |last: &str| {
        Reply::json(
            200,
            format!(
                r#"{{"data":[{{"id":"m1","status":"idle","created_at":1}}],"has_more":true,"last_id":"{last}"}}"#
            ),
        )
    };
    cycling.enqueue("GET", "/v1/sessions", vec![page("a"), page("b"), page("a")]);
    cycling.respond(
        Some("POST"),
        "/v1/projects",
        None,
        Reply::json(201, r#"{"id":"p2","name":"New"}"#),
    );
    assert_eq!(
        block_on(connected(cycling).rename_project(&project(None, "Old"), "New")),
        Err(SessionError::InvalidPagination)
    );
}

#[test]
fn working_members_and_project_pages_filter_and_publish() {
    let transport = RouteTransport::local();
    transport.enqueue(
        "GET",
        "/v1/sessions",
        vec![
            Reply::json(200, r#"{"data":[{"id":"run","status":"running","created_at":1},{"id":"ask","status":"idle","created_at":2,"pending_elicitations_count":1},{"id":"bg","status":"failed","created_at":3,"background_work_running":true}],"has_more":true,"last_id":"bg"}"#),
            Reply::json(200, r#"{"data":[{"id":"idle","status":"idle","created_at":4,"archived":true},{"id":"wait","status":"waiting","created_at":5}],"has_more":false}"#),
            Reply::json(200, r#"{"data":[{"id":"m1","status":"idle","created_at":1},{"id":"m2","status":"idle","created_at":1,"archived":true}],"has_more":true,"last_id":"m2"}"#),
            Reply::json(200, r#"{"data":[],"has_more":false}"#),
        ],
    );
    let core = connected(transport);
    assert_eq!(
        block_on(core.project_working_sessions(&project(Some("p1"), "Alpha"))),
        Ok(3)
    );
    let recorder = record(&core);
    let page = block_on(core.project_session_page("Alpha", None, 10)).unwrap();
    assert_eq!(
        page.sessions
            .iter()
            .map(|r| r.id.as_str())
            .collect::<Vec<_>>(),
        ["m1"]
    );
    assert_eq!(
        (page.next_cursor.as_deref(), recorder.take().len()),
        (Some("m2"), 1)
    );
    let req = core.transport().taken().pop().unwrap();
    assert_eq!(
        (
            query_value(&req, "project").as_deref(),
            query_value(&req, "visibility").as_deref()
        ),
        (Some("Alpha"), Some("mine"))
    );
    block_on(core.project_session_page("Alpha", None, 10)).unwrap();
    assert_eq!(recorder.take(), []);
}

#[test]
fn delete_and_save_order_handle_members_promotion_and_failures() {
    let transport = RouteTransport::local();
    members_page(&transport);
    transport.respond(
        Some("PATCH"),
        "/v1/sessions/m1",
        None,
        Reply::json(200, r#"{"id":"m1","status":"idle","created_at":1}"#),
    );
    transport.respond(
        Some("DELETE"),
        "/v1/projects/p1",
        None,
        Reply::json(200, "{}"),
    );
    transport.respond(
        Some("POST"),
        "/v1/projects",
        None,
        Reply::json(201, r#"{"id":"p2","name":"Legacy"}"#),
    );
    transport.respond(
        Some("PUT"),
        "/v1/projects/order",
        None,
        Reply::json(
            200,
            r#"{"sort_mode":"manual","ordered_project_ids":["p2","p1"]}"#,
        ),
    );
    let core = connected(transport);
    block_on(core.delete_project(&project(Some("p1"), "Alpha"))).unwrap();
    let saved =
        block_on(core.save_project_order(&[project(None, "Legacy"), project(Some("p1"), "Alpha")]))
            .unwrap();
    assert_eq!(
        saved,
        [project(Some("p2"), "Legacy"), project(Some("p1"), "Alpha")]
    );
    assert_eq!(
        core.transport().write_bodies(),
        [
            json!({"archived": true, "project_id": "", "labels": {"omni_project": ""}}),
            Value::Null,
            json!({"name": "Legacy"}),
            json!({"project_id": "p2", "labels": {"omni_project": ""}}),
            json!({"ordered_project_ids": ["p2", "p1"]}),
        ]
    );

    // Refused member patch aborts project DELETE.
    let failing = RouteTransport::local();
    members_page(&failing);
    failing.respond(
        Some("PATCH"),
        "/v1/sessions/m1",
        None,
        Reply::json(403, "{}"),
    );
    let core = connected(failing);
    assert_eq!(
        block_on(core.delete_project(&project(Some("p1"), "Alpha"))),
        Err(SessionError::Forbidden)
    );
    assert!(
        core.transport()
            .writes()
            .iter()
            .all(|r| r.method != "DELETE")
    );
}
