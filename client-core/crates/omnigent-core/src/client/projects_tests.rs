//! Projects: dual-read list and membership, create, rename (with promotion), order, and delete.

use serde_json::Value;

use super::super::SessionError as E;
use super::super::sessions::{SessionChange, SessionSummary};
use super::super::test_support::{
    RouteTransport, connected, core_ok, json_str, lines_after_connect, query_value, record, run,
};
use super::{ProjectSummary, project_members};

const SESS: &str = "/v1/sessions";
const PROJ: &str = "/v1/projects";
const ONE: &str = r#"{"data":[{"id":"m1","status":"idle","created_at":1}],"has_more":false}"#;
const M1: &str = r#"{"id":"m1","status":"idle","created_at":1}"#;

fn project(id: Option<&str>, name: &str) -> ProjectSummary {
    ProjectSummary {
        id: id.map(str::to_owned),
        name: name.to_owned(),
        icon: None,
        muted: false,
    }
}

#[test]
fn list_membership_move_and_create() {
    let raw = r#"[{"id":"p1","name":"Alpha","icon":"🔥","muted":true},{"id":null,"name":"Legacy","muted":true}]"#;
    let p = run(core_ok("/v1/sessions/projects", raw).projects()).unwrap();
    let alpha = ProjectSummary {
        icon: Some("🔥".into()),
        muted: true,
        ..project(Some("p1"), "Alpha")
    };
    assert_eq!(p, [alpha, project(None, "Legacy")]);
    assert_eq!(
        run(connected(RouteTransport::local()).projects()),
        Ok(Vec::new())
    );
    let sum = |id, t| SessionSummary::new(id, t, "");
    let fam = omnigent_protocol::sessions::SessionFamily {
        id: "root".into(),
        representative_id: Some("root".into()),
        representative_title: None,
        pinned: false,
        pinned_at: None,
    };
    let rows = [
        SessionSummary {
            family: Some(fam),
            ..sum("child", "Child")
        },
        SessionSummary {
            project_id: Some("p1".into()),
            ..sum("root", "Root")
        },
        SessionSummary {
            project_label: Some("Alpha".into()),
            owner: Some("me".into()),
            ..sum("b", "B")
        },
        SessionSummary {
            project_id: Some("p1".into()),
            owner: Some("other".into()),
            ..sum("c", "C")
        },
    ];
    let ps = [project(Some("p1"), "Alpha"), project(None, "Other")];
    assert_eq!(
        project_members(&ps, &rows, Some("me")),
        [vec!["child", "root", "b"], vec![]]
    );

    let t = RouteTransport::local();
    let sess_row = r#"{"data":[{"id":"a","status":"idle","created_at":7,"owner":"me","project_id":"p1","labels":{"omni_project":"Old"}}],"has_more":false}"#;
    t.ok(SESS, sess_row)
        .ok(
            "/v1/sessions/conv_a",
            r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":4}"#,
        )
        .queue(
            "POST",
            PROJ,
            [
                (201, r#"{"id":"p9","name":"New","config":{"icon":"⭐"}}"#),
                (201, "[]"),
            ],
        );
    let c = connected(t);
    let s = &run(c.sessions()).unwrap()[0];
    assert!(s.project_id.as_deref() == Some("p1") && s.project_label.as_deref() == Some("Old"));
    run(c.edit_session("conv_a", SessionChange::Project(Some("p1".into())))).unwrap();
    run(c.edit_session("conv_a", SessionChange::Project(None))).unwrap();
    assert_eq!(run(c.create_project("  ")), Err(E::InvalidTitle));
    let created = run(c.create_project(" New ")).unwrap();
    assert!(created.id.as_deref() == Some("p9") && created.icon.as_deref() == Some("⭐"));
    let want = r#"[{"project_id":"p1","labels":{"omni_project":""}},{"project_id":"","labels":{"omni_project":""}},{"name":"New"}]"#;
    assert_eq!(Value::Array(c.transport().write_bodies()), json_str(want));
    assert!(matches!(
        run(c.create_project("Alpha")),
        Err(E::DeliveryUncertain { .. })
    ));
}

#[test]
fn rename_working_pages_delete_and_save_order() {
    let t = RouteTransport::local();
    t.on_ok("GET", SESS, ONE)
        .on("POST", PROJ, 201, r#"{"id":"p2","name":"Renamed"}"#)
        .on_ok("PATCH", "/v1/sessions/m1", M1);
    let c = connected(t);
    let ren = run(c.rename_project(&project(None, "Legacy"), "Renamed")).unwrap();
    assert_eq!(ren.id.as_deref(), Some("p2"));
    let want = r#"[{"name":"Renamed"},{"project_id":"p2","labels":{"omni_project":""}}]"#;
    assert_eq!(Value::Array(c.transport().write_bodies()), json_str(want));
    let cycling = RouteTransport::local();
    let pg = |last| format!(r#"{{"data":[{M1}],"has_more":true,"last_id":"{last}"}}"#);
    cycling.queue_ok("GET", SESS, [pg("a"), pg("b"), pg("a")]);
    cycling.on("POST", PROJ, 201, r#"{"id":"p2","name":"New"}"#);
    assert_eq!(
        run(connected(cycling).rename_project(&project(None, "Old"), "New")),
        Err(E::InvalidPagination)
    );

    let t = RouteTransport::local();
    let pages = [
        r#"{"data":[{"id":"run","status":"running","created_at":1},{"id":"ask","status":"idle","created_at":2,"pending_elicitations_count":1},{"id":"bg","status":"failed","created_at":3,"background_work_running":true}],"has_more":true,"last_id":"bg"}"#,
        r#"{"data":[{"id":"idle","status":"idle","created_at":4,"archived":true}],"has_more":false}"#,
        r#"{"data":[{"id":"m1","status":"idle","created_at":1},{"id":"m2","status":"idle","created_at":1,"archived":true}],"has_more":true,"last_id":"m2"}"#,
    ];
    t.queue_ok("GET", SESS, pages);
    let c = connected(t);
    let alpha = project(Some("p1"), "Alpha");
    assert_eq!(run(c.project_working_sessions(&alpha)), Ok(3));
    let rec = record(&c);
    let page = run(c.project_session_page("Alpha", None, 10)).unwrap();
    assert!(
        page.sessions.len() == 1
            && page.next_cursor.as_deref() == Some("m2")
            && rec.take().len() == 1
    );
    let req = c.transport().taken().pop().unwrap();
    assert_eq!(query_value(&req, "project").as_deref(), Some("Alpha"));

    let t = RouteTransport::local();
    t.on_ok("GET", SESS, ONE)
        .on_ok("PATCH", "/v1/sessions/m1", M1)
        .on_ok("DELETE", "/v1/projects/p1", "{}")
        .on("POST", PROJ, 201, r#"{"id":"p2","name":"Legacy"}"#)
        .on_ok(
            "PUT",
            "/v1/projects/order",
            r#"{"sort_mode":"manual","ordered_project_ids":["p2","p1"]}"#,
        );
    let c = connected(t);
    run(c.delete_project(&alpha)).unwrap();
    let saved = run(c.save_project_order(&[project(None, "Legacy"), alpha.clone()])).unwrap();
    assert_eq!(saved, [project(Some("p2"), "Legacy"), alpha]);
    assert!(
        lines_after_connect(&c)
            .iter()
            .any(|l| l == "DELETE /v1/projects/p1")
    );
}
