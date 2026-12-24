//! Workflow calls: pagination, draft/clone/delete, plan fallback, run messages, and grants.

use futures::executor::block_on;
use serde_json::{Value, json};

use super::super::SessionError;
use super::super::test_support::{
    Reply, RouteTransport, body_json, connected, path_of, query_value,
};
use crate::session_journal::PlanStep;
use crate::workflows::proposal::DescriptionWrite;

const ID: &str = "0123456789abcdef0123456789abcdef";
const SESSION: &str = "fedcba9876543210fedcba9876543210";

fn workflow(name: &str) -> Value {
    json!({"id": ID, "object": "workflow", "name": name, "description": "Rerun the suite",
        "created_at": 1, "updated_at": 2, "is_draft": false, "viewer_role": "owner",
        "steps": [{"id": "a", "name": "A", "goal": null, "depends_on": []}]})
}

fn step() -> PlanStep {
    PlanStep {
        id: "a".to_owned(),
        name: "A".to_owned(),
        goal: Some("Do A".to_owned()),
        depends_on: vec![],
    }
}

#[test]
fn run_message_and_journal_position_contracts() {
    let core = connected(RouteTransport::local());
    let run = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
    core.transport().enqueue(
        "POST",
        &format!("/v1/sessions/{SESSION}/events"),
        vec![
            Reply::json(200, r#"{"queued":false}"#),
            Reply::json(200, r#"{"queued":false,"denied":true,"reason":"policy"}"#),
        ],
    );
    block_on(core.send_workflow_run_message(SESSION, run, "Stop now.")).unwrap();
    let body = core.transport().write_bodies().pop().unwrap();
    assert_eq!(
        (
            &body["workflow_run_id"],
            &body["type"],
            &body["data"]["content"][0]["text"]
        ),
        (&json!(run), &json!("message"), &json!("Stop now."))
    );
    assert_eq!(
        block_on(core.send_workflow_run_message(SESSION, run, "Go")).unwrap_err(),
        SessionError::MessageDenied {
            reason: Some("policy".to_owned())
        }
    );

    core.transport().enqueue(
        "GET",
        &format!("/v1/sessions/{SESSION}/journal"),
        vec![
            Reply::json(
                200,
                r#"{"data":[{"id":"e","position":4,"created_at":1,"kind":"note"}]}"#,
            ),
            Reply::json(200, r#"{"data":[]}"#),
            Reply::json(400, r#"{"error":{"code":"stale_cursor"}}"#),
        ],
    );
    assert_eq!(
        block_on(core.journal_entry_position(SESSION, "entry")).unwrap(),
        Some(5)
    );
    let req = core.transport().taken().pop().unwrap();
    assert_eq!(
        (
            query_value(&req, "order").as_deref(),
            query_value(&req, "after").as_deref()
        ),
        (Some("desc"), Some("entry"))
    );
    assert_eq!(
        block_on(core.journal_entry_position(SESSION, "entry")).unwrap(),
        Some(0)
    );
    assert_eq!(
        block_on(core.journal_entry_position(SESSION, "gone")).unwrap(),
        None
    );
}

#[test]
#[allow(clippy::too_many_lines, reason = "consolidated scenario test")]
fn lists_runs_and_automation_steps_paginate() {
    let core = connected(RouteTransport::local());
    let runs = format!("/v1/workflows/{ID}/runs");
    let run_id = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
    let steps_path = format!("/v1/scheduled-tasks/{ID}/run-steps");
    let run = |id: &str| json!({"run_id": id, "plan_id": ID, "is_current": false, "workflow_id": null, "steps": [{"id": "a", "name": "A", "depends_on": []}], "statuses": []});
    core.transport()
        .ok(
            "/v1/workflows",
            json!({"data": [workflow("A")], "has_more": true, "next_cursor": "n"}).to_string(),
        )
        .ok(
            "/v1/workflows/shared",
            json!({"data": [workflow("B")], "next_cursor": null}).to_string(),
        )
        .ok(&runs, r#"{"data":[],"next_cursor":"older"}"#)
        .ok(
            &format!("{runs}/{run_id}/descendant_runs"),
            r#"{"data":[],"next_cursor":null}"#,
        )
        .enqueue(
            "GET",
            &steps_path,
            vec![
                Reply::json(
                    200,
                    json!({"runs": [run("r1")], "next_cursor": "r1"}).to_string(),
                ),
                Reply::json(
                    200,
                    json!({"runs": [run("r2")], "next_cursor": "r2"}).to_string(),
                ),
            ],
        );

    assert_eq!(
        block_on(core.workflows(Some("c1")))
            .unwrap()
            .next_cursor
            .as_deref(),
        Some("n")
    );
    let req = core.transport().taken().pop().unwrap();
    assert_eq!(
        (
            query_value(&req, "limit").as_deref(),
            query_value(&req, "after").as_deref()
        ),
        (Some("200"), Some("c1"))
    );
    assert!(block_on(core.shared_workflows(None)).unwrap().workflows[0].shared_with_me);
    assert_eq!(
        block_on(core.workflow(ID)).unwrap_err(),
        SessionError::HttpStatus { status: 404 }
    );

    assert_eq!(
        block_on(core.workflow_runs(ID, Some("b1"), Some(SESSION)))
            .unwrap()
            .next_cursor
            .as_deref(),
        Some("older")
    );
    block_on(core.workflow_run_descendants(ID, run_id, SESSION, Some("d1"))).unwrap();
    let desc_req = core.transport().taken().pop().unwrap();
    assert_eq!(
        (
            query_value(&desc_req, "after").as_deref(),
            query_value(&desc_req, "session_id").as_deref()
        ),
        (Some("d1"), Some(SESSION))
    );

    let ids: Vec<_> = block_on(core.automation_run_steps(ID))
        .unwrap()
        .into_iter()
        .map(|r| r.run_id)
        .collect();
    assert_eq!(ids, ["r1", "r2"], "stops after two pages");
    let reqs: Vec<_> = core
        .transport()
        .taken()
        .into_iter()
        .filter(|r| path_of(r) == steps_path)
        .collect();
    assert_eq!(
        (
            query_value(&reqs[0], "limit").as_deref(),
            query_value(&reqs[1], "after").as_deref()
        ),
        (Some("50"), Some("r1"))
    );
}

#[test]
fn draft_clone_and_delete_contracts() {
    let core = connected(RouteTransport::local());
    assert!(matches!(
        block_on(core.create_workflow_draft("  ", "Do it")),
        Err(SessionError::InvalidInput { .. })
    ));
    assert_eq!(core.transport().writes(), []);

    core.transport().ok(
        &format!("/v1/workflows/{ID}"),
        workflow("Triage").to_string(),
    );
    core.transport().enqueue(
        "POST",
        "/v1/workflows",
        vec![
            Reply::json(200, workflow("Fix flaky").to_string()),
            Reply::json(409, r#"{"detail":"taken"}"#),
            Reply::json(200, workflow("Triage (copy 2)").to_string()),
        ],
    );
    assert_eq!(
        block_on(core.create_workflow_draft(" Fix flaky ", " Rerun "))
            .unwrap()
            .workflow
            .name,
        "Fix flaky"
    );
    assert_eq!(
        block_on(core.clone_workflow(ID)).unwrap().workflow.name,
        "Triage (copy 2)"
    );
    let bodies = core.transport().write_bodies();
    assert_eq!(
        bodies[0],
        json!({"name": "Fix flaky", "description": "Rerun", "steps": []})
    );
    assert_eq!(
        (&bodies[1]["name"], &bodies[2]["name"]),
        (&json!("Triage (copy)"), &json!("Triage (copy 2)"))
    );

    core.transport().ok(
        &format!("/v1/workflows/{ID}"),
        json!({"id": ID, "deleted": true}).to_string(),
    );
    block_on(core.delete_workflow(ID)).unwrap();
    let del = core.transport().writes().pop().unwrap();
    assert_eq!(del.method, "DELETE");
    assert_eq!(path_of(&del), format!("/v1/workflows/{ID}"));
}

#[test]
fn save_plan_description_and_planning_session_patches() {
    let core = connected(RouteTransport::local());
    let path = format!("/v1/workflows/{ID}");
    let write = DescriptionWrite {
        description: "New".to_owned(),
        expected_description: "Old".to_owned(),
        description_source: "plan-3".to_owned(),
    };
    core.transport().enqueue("PATCH", &path, vec![
        Reply::json(422, json!({"detail": [{"type": "extra_forbidden", "loc": ["body", "expected_description"]}]}).to_string()),
        Reply::json(200, workflow("Triage").to_string()),
        Reply::json(200, workflow("Triage").to_string()),
        Reply::json(200, workflow("Triage").to_string()),
    ]);
    block_on(core.save_workflow_plan(ID, &[step()], Some(&write))).unwrap();
    block_on(core.save_workflow_description(ID, " Mine ")).unwrap();
    block_on(core.set_workflow_planning_session(ID, SESSION)).unwrap();
    assert!(matches!(
        block_on(core.save_workflow_description(ID, " ")),
        Err(SessionError::InvalidInput { .. })
    ));
    let bodies = core.transport().write_bodies();
    assert_eq!(
        (
            &bodies[0]["expected_description"],
            &bodies[0]["description_source"]
        ),
        (&json!("Old"), &json!("plan-3"))
    );
    assert_eq!(
        bodies[1],
        json!({"steps": [{"id": "a", "name": "A", "goal": "Do A", "depends_on": []}]})
    );
    assert_eq!(bodies[2], json!({"description": "Mine"}));
    assert_eq!(bodies[3], json!({"planning_session_id": SESSION}));
}

#[test]
fn grants_list_add_and_remove_read_access() {
    let core = connected(RouteTransport::local());
    let path = format!("/v1/workflows/{ID}/permissions");
    core.transport().ok(&path, r#"{"permissions":[{"user_id":"owner","level":4},{"user_id":"ada@example.com","display_name":"Ada","level":1}],"next_cursor":null}"#);
    let grants = block_on(core.workflow_grants(ID)).unwrap();
    assert_eq!((grants.len(), grants[0].display_name.as_str()), (1, "Ada"));
    block_on(core.grant_workflow_access(ID, " bob@example.com ")).unwrap();
    let put = core.transport().writes().pop().unwrap();
    assert_eq!(
        (put.method.as_str(), body_json(&put)),
        ("PUT", json!({"user_id": "bob@example.com", "level": 1}))
    );
    core.transport()
        .ok(&format!("{path}/bob@example.com"), "{}");
    block_on(core.revoke_workflow_access(ID, "bob@example.com")).unwrap();
    assert_eq!(
        path_of(&core.transport().writes().pop().unwrap()),
        format!("{path}/bob@example.com")
    );
}
