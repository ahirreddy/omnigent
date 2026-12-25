//! Projects: dual-read list and membership, create, rename (with promotion), order, and delete.

use super::super::sessions::{SessionChange, SessionSummary};
use super::super::test_support::prelude::*;
use super::{ProjectSummary, project_members};
use SessionError as E;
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
    let c = core_ok(
        SESS,
        r#"{"data":[{"id":"a","status":"idle","created_at":7,"owner":"me","project_id":"p1","labels":{"omni_project":"Old"}}],"has_more":false}"#,
    );
    c.transport()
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
    let s = run(c.sessions()).unwrap();
    run(c.edit_session("conv_a", SessionChange::Project(Some("p1".into())))).unwrap();
    run(c.edit_session("conv_a", SessionChange::Project(None))).unwrap();
    let blank = run(c.create_project("  "));
    let created = run(c.create_project(" New ")).unwrap();
    let unc = run(c.create_project("Alpha"));
    asserts! {
        s[0].project_id.as_deref() == Some("p1") && s[0].project_label.as_deref() == Some("Old");
        created.id.as_deref() == Some("p9") && created.icon.as_deref() == Some("⭐");
    }
    chk! { unc => Err(E::DeliveryUncertain { .. }); }
    eqs! {
        (p, run(core_local().projects()), blank) => (vec![alpha, project(None, "Legacy")], Ok(Vec::new()), Err(E::InvalidTitle));
        project_members(&ps, &rows, Some("me")) => [vec!["child", "root", "b"], vec![]];
        Value::Array(c.transport().write_bodies()) => json!([{"project_id": "p1", "labels": {"omni_project": ""}}, {"project_id": "", "labels": {"omni_project": ""}}, {"name": "New"}]);
    }
}

#[test]
fn rename_working_pages_delete_and_save_order() {
    let c = core_local();
    c.transport()
        .on_ok("GET", SESS, ONE)
        .on("POST", PROJ, 201, r#"{"id":"p2","name":"Renamed"}"#)
        .on_ok("PATCH", "/v1/sessions/m1", M1);
    let ren = run(c.rename_project(&project(None, "Legacy"), "Renamed")).unwrap();
    let pg = |last| format!(r#"{{"data":[{M1}],"has_more":true,"last_id":"{last}"}}"#);
    let cyc = core_queue_ok("GET", SESS, [pg("a"), pg("b"), pg("a")]);
    cyc.transport()
        .on("POST", PROJ, 201, r#"{"id":"p2","name":"New"}"#);
    let cyc_err = run(cyc.rename_project(&project(None, "Old"), "New"));
    let c2 = core_queue_ok(
        "GET",
        SESS,
        [
            r#"{"data":[{"id":"run","status":"running","created_at":1},{"id":"ask","status":"idle","created_at":2,"pending_elicitations_count":1},{"id":"bg","status":"failed","created_at":3,"background_work_running":true}],"has_more":true,"last_id":"bg"}"#,
            r#"{"data":[{"id":"idle","status":"idle","created_at":4,"archived":true}],"has_more":false}"#,
            r#"{"data":[{"id":"m1","status":"idle","created_at":1},{"id":"m2","status":"idle","created_at":1,"archived":true}],"has_more":true,"last_id":"m2"}"#,
        ],
    );
    let alpha = project(Some("p1"), "Alpha");
    let working = run(c2.project_working_sessions(&alpha));
    let rec = record(&c2);
    let page = run(c2.project_session_page("Alpha", None, 10)).unwrap();
    let proj_q = query_value(&c2.transport().taken().pop().unwrap(), "project");
    let c3 = core_local();
    c3.transport()
        .on_ok("GET", SESS, ONE)
        .on_ok("PATCH", "/v1/sessions/m1", M1)
        .on_ok("DELETE", "/v1/projects/p1", "{}")
        .on("POST", PROJ, 201, r#"{"id":"p2","name":"Legacy"}"#)
        .on_ok(
            "PUT",
            "/v1/projects/order",
            r#"{"sort_mode":"manual","ordered_project_ids":["p2","p1"]}"#,
        );
    run(c3.delete_project(&alpha)).unwrap();
    let saved = run(c3.save_project_order(&[project(None, "Legacy"), alpha.clone()])).unwrap();
    asserts! {
        page.sessions.len() == 1 && page.next_cursor.as_deref() == Some("m2") && rec.take().len() == 1;
        lines_after_connect(&c3).iter().any(|l| l == "DELETE /v1/projects/p1");
    }
    eqs! {
        (ren.id.as_deref(), Value::Array(c.transport().write_bodies()), cyc_err) => (Some("p2"), json!([{"name": "Renamed"}, {"project_id": "p2", "labels": {"omni_project": ""}}]), Err(E::InvalidPagination));
        (working, proj_q.as_deref(), saved) => (Ok(3), Some("Alpha"), vec![project(Some("p2"), "Legacy"), alpha]);
    }
}
