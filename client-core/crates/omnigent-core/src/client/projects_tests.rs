//! Projects: the dual-read list and membership, create, rename (with promotion) and delete.

use futures::executor::block_on;
use serde_json::json;

use super::super::SessionError;
use super::super::sessions::{SessionChange, SessionSummary};
use super::super::test_support::{
    Reply, RouteTransport, connected, lines_after_connect, path_of, query_value,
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

#[test]
fn lists_first_class_and_label_projects_with_icons() {
    let transport = RouteTransport::local();
    transport.ok(
        "/v1/sessions/projects",
        r#"[{"id":"p1","name":"Alpha","icon":"🔥","muted":true},{"id":null,"name":"Legacy","muted":true}]"#,
    );
    let core = connected(transport);
    let projects = block_on(core.projects()).unwrap();
    assert_eq!(
        projects,
        vec![
            ProjectSummary {
                icon: Some("🔥".into()),
                muted: true,
                ..project(Some("p1"), "Alpha")
            },
            project(None, "Legacy"),
        ]
    );

    // An older server without projects.
    let core = connected(RouteTransport::local());
    assert_eq!(block_on(core.projects()), Ok(Vec::new()));

    let malformed = RouteTransport::local();
    malformed.ok("/v1/sessions/projects", r#"{"data":[]}"#);
    let core = connected(malformed);
    assert!(matches!(
        block_on(core.projects()),
        Err(SessionError::MalformedResponse { .. })
    ));
}

#[test]
fn nested_member_follows_the_representative_into_its_project() {
    let root = SessionSummary {
        project_id: Some("p".into()),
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
    let rows = project_members(&[project(Some("p"), "Team")], &[child, root], None);
    assert_eq!(rows, [vec!["child", "root"]]);
}

#[test]
fn membership_is_dual_read_and_owner_only() {
    let by_id = SessionSummary {
        project_id: Some("p1".into()),
        ..SessionSummary::new("a", "A", "")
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
    let loose = SessionSummary::new("d", "D", "");
    let members = project_members(
        &[project(Some("p1"), "Alpha"), project(None, "Other")],
        &[by_id, by_label, shared, loose],
        Some("me"),
    );
    assert_eq!(members, vec![vec!["a".to_owned(), "b".to_owned()], vec![]]);
}

#[test]
fn summaries_carry_owner_creation_and_project() {
    let transport = RouteTransport::local();
    transport.ok(
        "/v1/sessions",
        r#"{"data":[{"id":"a","status":"idle","created_at":7,"owner":"me","project_id":"p1","labels":{"omni_project":"Old"}}],"has_more":false}"#,
    );
    let core = connected(transport);
    let sessions = block_on(core.sessions()).unwrap();
    assert_eq!(sessions[0].created_at, 7);
    assert_eq!(sessions[0].owner.as_deref(), Some("me"));
    assert_eq!(sessions[0].project_id.as_deref(), Some("p1"));
    assert_eq!(sessions[0].project_label.as_deref(), Some("Old"));
}

#[test]
fn moving_files_by_id_and_clears_the_legacy_label() {
    let transport = RouteTransport::local();
    let snapshot = r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":4}"#;
    transport.ok("/v1/sessions/conv_a", snapshot);
    let core = connected(transport);
    block_on(core.edit_session("conv_a", SessionChange::Project(Some("p1".into())))).unwrap();
    block_on(core.edit_session("conv_a", SessionChange::Project(None))).unwrap();
    assert_eq!(lines_after_connect(&core), ["PATCH /v1/sessions/conv_a"; 2]);
    assert_eq!(
        core.transport().write_bodies(),
        vec![
            json!({"project_id": "p1", "labels": {"omni_project": ""}}),
            json!({"project_id": "", "labels": {"omni_project": ""}}),
        ]
    );
}

#[test]
fn create_validates_the_name() {
    let transport = RouteTransport::local();
    transport.respond(
        Some("POST"),
        "/v1/projects",
        None,
        Reply::json(201, r#"{"id":"p9","name":"New","config":{"icon":"⭐"}}"#),
    );
    let core = connected(transport);
    for name in ["  ".to_owned(), "x".repeat(121)] {
        assert_eq!(
            block_on(core.create_project(&name)),
            Err(SessionError::InvalidTitle)
        );
    }
    let created = block_on(core.create_project(" New ")).unwrap();
    assert_eq!(created.id.as_deref(), Some("p9"));
    assert_eq!(created.icon.as_deref(), Some("⭐"));
    assert_eq!(
        core.transport().write_bodies(),
        vec![json!({"name": "New"})]
    );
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
fn renaming_a_label_project_promotes_it_and_refiles_members() {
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
    let renamed = block_on(core.rename_project(&project(None, "Legacy"), "Renamed")).unwrap();
    assert_eq!(renamed.id.as_deref(), Some("p2"));
    assert_eq!(
        core.transport().write_bodies(),
        vec![
            json!({"name": "Renamed"}),
            json!({"project_id": "p2", "labels": {"omni_project": ""}}),
        ]
    );
    let list = core
        .transport()
        .taken()
        .into_iter()
        .find(|request| request.method == "GET" && path_of(request) == "/v1/sessions")
        .unwrap();
    assert_eq!(query_value(&list, "project").as_deref(), Some("Legacy"));
}

#[test]
fn working_members_are_counted_across_pages_archived_included() {
    let transport = RouteTransport::local();
    transport.enqueue(
        "GET",
        "/v1/sessions",
        vec![
            Reply::json(
                200,
                r#"{"object":"list","data":[
                    {"id":"run","status":"running","created_at":1},
                    {"id":"ask","status":"idle","created_at":2,"pending_elicitations_count":1},
                    {"id":"bg","status":"failed","created_at":3,"background_work_running":true}
                ],"has_more":true,"last_id":"bg"}"#,
            ),
            Reply::json(
                200,
                r#"{"object":"list","data":[
                    {"id":"idle","status":"idle","created_at":4,"archived":true},
                    {"id":"wait","status":"waiting","created_at":5}
                ],"has_more":false}"#,
            ),
        ],
    );
    let core = connected(transport);
    assert_eq!(
        block_on(core.project_working_sessions(&project(Some("p1"), "Alpha"))),
        Ok(3)
    );
    let reads: Vec<_> = core
        .transport()
        .taken()
        .into_iter()
        .filter(|request| path_of(request) == "/v1/sessions")
        .collect();
    assert_eq!(reads.len(), 2);
    assert_eq!(query_value(&reads[0], "project").as_deref(), Some("Alpha"));
    assert_eq!(
        query_value(&reads[0], "include_archived").as_deref(),
        Some("true")
    );
    assert!(
        core.transport().writes().is_empty(),
        "counting writes nothing"
    );
}

#[test]
fn deleting_archives_and_unfiles_members_and_keeps_the_project_on_failure() {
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
    let core = connected(transport);
    block_on(core.delete_project(&project(Some("p1"), "Alpha"))).unwrap();
    assert_eq!(
        core.transport().write_bodies(),
        vec![
            json!({"archived": true, "project_id": "", "labels": {"omni_project": ""}}),
            serde_json::Value::Null,
        ],
        "the member, then the project itself"
    );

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
            .all(|request| request.method != "DELETE")
    );
}

#[test]
fn saving_the_order_promotes_label_projects_and_puts_every_id() {
    let transport = RouteTransport::local();
    members_page(&transport);
    transport.respond(
        Some("POST"),
        "/v1/projects",
        None,
        Reply::json(201, r#"{"id":"p2","name":"Legacy"}"#),
    );
    transport.respond(
        Some("PATCH"),
        "/v1/sessions/m1",
        None,
        Reply::json(200, r#"{"id":"m1","status":"idle","created_at":1}"#),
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
    let saved =
        block_on(core.save_project_order(&[project(None, "Legacy"), project(Some("p1"), "Alpha")]))
            .unwrap();
    assert_eq!(
        saved,
        vec![project(Some("p2"), "Legacy"), project(Some("p1"), "Alpha")]
    );
    assert_eq!(
        core.transport().write_bodies(),
        vec![
            json!({"name": "Legacy"}),
            json!({"project_id": "p2", "labels": {"omni_project": ""}}),
            json!({"ordered_project_ids": ["p2", "p1"]}),
        ]
    );
}

#[test]
fn a_project_page_lists_its_unarchived_sessions_and_publishes_them() {
    let transport = RouteTransport::local();
    transport.ok(
        "/v1/sessions",
        r#"{"data":[
            {"id":"m1","status":"idle","created_at":1},
            {"id":"m2","status":"idle","created_at":1,"archived":true}
           ],"has_more":true,"last_id":"m2"}"#,
    );
    let core = connected(transport);
    let recorder = super::super::test_support::record(&core);
    let page = block_on(core.project_session_page("Alpha", None, 10)).unwrap();
    assert_eq!(
        page.sessions
            .iter()
            .map(|row| row.id.as_str())
            .collect::<Vec<_>>(),
        ["m1"]
    );
    assert_eq!(page.next_cursor.as_deref(), Some("m2"));
    let request = core.transport().taken().pop().unwrap();
    assert_eq!(query_value(&request, "project").as_deref(), Some("Alpha"));
    assert_eq!(query_value(&request, "visibility").as_deref(), Some("mine"));
    assert_eq!(recorder.take().len(), 1, "both rows are published");

    core.transport()
        .ok("/v1/sessions", r#"{"data":[],"has_more":false}"#);
    block_on(core.project_session_page("Alpha", None, 10)).unwrap();
    assert_eq!(recorder.take().len(), 0, "an empty page publishes nothing");
}

#[test]
fn a_project_with_a_non_string_id_is_unreadable() {
    let transport = RouteTransport::local();
    transport.ok("/v1/sessions/projects", r#"[{"id":7,"name":"Alpha"}]"#);
    let core = connected(transport);
    assert!(matches!(
        block_on(core.projects()),
        Err(SessionError::MalformedResponse { .. })
    ));
}

#[test]
fn an_unreadable_create_acknowledgement_is_uncertain() {
    let transport = RouteTransport::local();
    transport.respond(Some("POST"), "/v1/projects", None, Reply::json(201, "[]"));
    let core = connected(transport);
    assert!(matches!(
        block_on(core.create_project("Alpha")),
        Err(SessionError::DeliveryUncertain { .. })
    ));
}

#[test]
fn renaming_a_first_class_project_patches_it_and_refiles_every_page_of_members() {
    let transport = RouteTransport::local();
    transport.enqueue(
        "GET",
        "/v1/sessions",
        vec![
            Reply::json(
                200,
                r#"{"data":[{"id":"m1","status":"idle","created_at":1}],"has_more":true,"last_id":"m1"}"#,
            ),
            Reply::json(
                200,
                r#"{"data":[{"id":"m2","status":"idle","created_at":1}],"has_more":false}"#,
            ),
        ],
    );
    transport.respond(
        Some("PATCH"),
        "/v1/projects/p1",
        None,
        Reply::json(200, r#"{"id":"p1","name":"New"}"#),
    );
    for member in ["m1", "m2"] {
        transport.respond(
            Some("PATCH"),
            &format!("/v1/sessions/{member}"),
            None,
            Reply::json(
                200,
                format!(r#"{{"id":"{member}","status":"idle","created_at":1}}"#),
            ),
        );
    }
    let core = connected(transport);
    let renamed = block_on(core.rename_project(&project(Some("p1"), "Old"), "New")).unwrap();
    assert_eq!(renamed.name, "New");
    assert_eq!(core.transport().writes().len(), 3);
}

#[test]
fn renames_fail_clearly_on_bad_replies_and_repeated_cursors() {
    let rename = |transport: RouteTransport| {
        let core = connected(transport);
        block_on(core.rename_project(&project(Some("p1"), "Old"), "New"))
    };
    let unreadable = RouteTransport::local();
    unreadable.respond(
        Some("PATCH"),
        "/v1/projects/p1",
        None,
        Reply::json(200, "7"),
    );
    assert!(matches!(
        rename(unreadable),
        Err(SessionError::DeliveryUncertain { .. })
    ));

    let nameless = RouteTransport::local();
    nameless.respond(
        Some("PATCH"),
        "/v1/projects/p1",
        None,
        Reply::json(200, r#"{"name":"New"}"#),
    );
    assert!(matches!(
        rename(nameless),
        Err(SessionError::DeliveryUncertain { .. })
    ));

    let bad_id = connected(RouteTransport::local());
    assert!(matches!(
        block_on(bad_id.rename_project(&project(Some("../p"), "Old"), "New")),
        Err(SessionError::InvalidIdentifier { .. })
    ));

    let looping = RouteTransport::local();
    looping.respond(
        Some("PATCH"),
        "/v1/projects/p1",
        None,
        Reply::json(200, r#"{"id":"p1","name":"New"}"#),
    );
    looping.ok(
        "/v1/sessions",
        r#"{"data":[],"has_more":true,"last_id":"same"}"#,
    );
    let core = connected(looping);
    assert_eq!(
        block_on(core.rename_project(&project(Some("p1"), "Old"), "New")),
        Err(SessionError::InvalidPagination),
        "a server repeating its cursor cannot loop the rename forever"
    );

    let garbled = RouteTransport::local();
    garbled.respond(
        Some("PATCH"),
        "/v1/projects/p1",
        None,
        Reply::json(200, r#"{"id":"p1","name":"New"}"#),
    );
    garbled.ok("/v1/sessions", "[]");
    assert!(matches!(
        rename(garbled),
        Err(SessionError::MalformedResponse { .. })
    ));
}

#[test]
fn deleting_a_label_only_project_has_no_row_to_delete() {
    let transport = RouteTransport::local();
    transport.ok("/v1/sessions", r#"{"data":[],"has_more":false}"#);
    let core = connected(transport);
    block_on(core.delete_project(&project(None, "Legacy"))).unwrap();
    assert_eq!(core.transport().writes().len(), 0);
}

#[test]
fn a_member_patch_answered_with_garbage_is_uncertain() {
    let transport = RouteTransport::local();
    transport.respond(
        Some("POST"),
        "/v1/projects",
        None,
        Reply::json(201, r#"{"id":"p2","name":"Renamed"}"#),
    );
    members_page(&transport);
    transport.respond(
        Some("PATCH"),
        "/v1/sessions/m1",
        None,
        Reply::json(200, "[]"),
    );
    let core = connected(transport);
    assert!(matches!(
        block_on(core.rename_project(&project(None, "Legacy"), "Renamed")),
        Err(SessionError::DeliveryUncertain { .. })
    ));
}

#[test]
fn renaming_stops_when_the_member_pages_cycle() {
    let transport = RouteTransport::local();
    let page = |last: &str| {
        Reply::json(
            200,
            format!(
                r#"{{"data":[{{"id":"m1","status":"idle","created_at":1}}],"has_more":true,"last_id":"{last}"}}"#
            ),
        )
    };
    transport.enqueue(
        "GET",
        "/v1/sessions",
        vec![page("first"), page("second"), page("first")],
    );
    transport.respond(
        Some("POST"),
        "/v1/projects",
        None,
        Reply::json(201, r#"{"id":"p2","name":"New"}"#),
    );
    let core = connected(transport);
    assert_eq!(
        block_on(core.rename_project(&project(None, "Old"), "New")),
        Err(SessionError::InvalidPagination)
    );
}
