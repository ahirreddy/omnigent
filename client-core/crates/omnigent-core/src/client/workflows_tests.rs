//! Workflow calls: pagination, draft/clone/delete, plan fallback, run messages, and grants.

#![allow(clippy::too_many_lines, reason = "consolidated test cases")]
use super::super::SessionError::{HttpStatus, InvalidInput, MessageDenied};
use super::super::test_support::{RouteTransport, connected, json_str, path_of, query_value, run};
use crate::session_journal::PlanStep;
use crate::testing::{chk, eqs};
use crate::workflows::proposal::DescriptionWrite;
const ID: &str = "0123456789abcdef0123456789abcdef";
const SESSION: &str = "fedcba9876543210fedcba9876543210";
fn workflow(name: &str) -> String {
    format!(
        r#"{{"id":"{ID}","object":"workflow","name":"{name}","description":"Rerun","created_at":1,"updated_at":2,"is_draft":false,"viewer_role":"owner","steps":[{{"id":"a","name":"A","goal":null,"depends_on":[]}}]}}"#
    )
}

#[test]
fn run_messages_journal_and_paginated_reads() {
    let core = connected(RouteTransport::local());
    let api = core.transport();
    let rid = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
    api.queue_ok(
        "POST",
        &format!("/v1/sessions/{SESSION}/events"),
        [
            r#"{"queued":false}"#,
            r#"{"queued":false,"denied":true,"reason":"policy"}"#,
        ],
    );
    api.queue(
        "GET",
        &format!("/v1/sessions/{SESSION}/journal"),
        [
            (
                200,
                r#"{"data":[{"id":"e","position":4,"created_at":1,"kind":"note"}]}"#,
            ),
            (400, r#"{"error":{"code":"stale_cursor"}}"#),
        ],
    );
    run(core.send_workflow_run_message(SESSION, rid, "Stop now.")).unwrap();
    let sent_rid = api.last_body()["workflow_run_id"].clone();
    let denied = run(core.send_workflow_run_message(SESSION, rid, "Go")).unwrap_err();
    let (j1, j2) = (
        run(core.journal_entry_position(SESSION, "entry")).unwrap(),
        run(core.journal_entry_position(SESSION, "gone")).unwrap(),
    );
    let runs = format!("/v1/workflows/{ID}/runs");
    let pg = |id: &str| {
        format!(
            r#"{{"runs":[{{"run_id":"{id}","plan_id":"{ID}","is_current":false,"workflow_id":null,"steps":[{{"id":"a","name":"A","depends_on":[]}}],"statuses":[]}}],"next_cursor":"{id}"}}"#
        )
    };
    api.ok(
        "/v1/workflows",
        format!(
            r#"{{"data":[{}],"has_more":true,"next_cursor":"n"}}"#,
            workflow("A")
        ),
    )
    .ok(
        "/v1/workflows/shared",
        format!(r#"{{"data":[{}],"next_cursor":null}}"#, workflow("B")),
    )
    .ok(&runs, r#"{"data":[],"next_cursor":"older"}"#)
    .ok(
        &format!("{runs}/{rid}/descendant_runs"),
        r#"{"data":[],"next_cursor":null}"#,
    )
    .queue_ok(
        "GET",
        &format!("/v1/scheduled-tasks/{ID}/run-steps"),
        [pg("r1"), pg("r2")],
    );
    let wf_cur = run(core.workflows(Some("c1"))).unwrap().next_cursor;
    assert!(run(core.shared_workflows(None)).unwrap().workflows[0].shared_with_me);
    let (w404, run_cur) = (
        run(core.workflow(ID)).unwrap_err(),
        run(core.workflow_runs(ID, Some("b1"), Some(SESSION)))
            .unwrap()
            .next_cursor,
    );
    run(core.workflow_run_descendants(ID, rid, SESSION, Some("d1"))).unwrap();
    let desc_sess = query_value(&api.taken().pop().unwrap(), "session_id");
    eqs! {
        (sent_rid.as_str(), denied, j1, j2) => (Some(rid), MessageDenied { reason: Some("policy".into()) }, Some(5), None);
        (wf_cur.as_deref(), w404, run_cur.as_deref(), desc_sess.as_deref()) => (Some("n"), HttpStatus { status: 404 }, Some("older"), Some(SESSION));
        run(core.automation_run_steps(ID)).unwrap().into_iter().map(|x| x.run_id).collect::<Vec<_>>() => ["r1", "r2"];
    }
}

#[test]
fn draft_clone_delete_plan_patches_and_grants() {
    let core = connected(RouteTransport::local());
    let api = core.transport();
    let path = format!("/v1/workflows/{ID}");
    api.ok(&path, workflow("Triage")).queue(
        "POST",
        "/v1/workflows",
        [
            (200, workflow("Fix")),
            (409, r#"{"detail":"taken"}"#.into()),
            (200, workflow("Triage (copy 2)")),
        ],
    );
    let (n1, n2) = (
        run(core.create_workflow_draft(" Fix ", " Rerun "))
            .unwrap()
            .workflow
            .name,
        run(core.clone_workflow(ID)).unwrap().workflow.name,
    );
    let copy_name = api.write_bodies()[1]["name"].clone();
    api.on_ok(
        "DELETE",
        &path,
        format!(r#"{{"id":"{ID}","deleted":true}}"#),
    );
    run(core.delete_workflow(ID)).unwrap();
    let del_m = api.writes().pop().unwrap().method;
    let desc = DescriptionWrite {
        description: "New".into(),
        expected_description: "Old".into(),
        description_source: "plan-3".into(),
    };
    let step = PlanStep {
        id: "a".into(),
        name: "A".into(),
        goal: Some("Do A".into()),
        depends_on: Vec::new(),
    };
    let triage = workflow("Triage");
    api.queue(
        "PATCH",
        &path,
        [
            (
                422,
                r#"{"detail":[{"type":"extra_forbidden","loc":["body","expected_description"]}]}"#
                    .to_owned(),
            ),
            (200, triage.clone()),
            (200, triage.clone()),
            (200, triage),
        ],
    );
    run(core.save_workflow_plan(ID, &[step], Some(&desc))).unwrap();
    run(core.save_workflow_description(ID, " Mine ")).unwrap();
    run(core.set_workflow_planning_session(ID, SESSION)).unwrap();
    let all = api.write_bodies();
    let tail = &all[all.len() - 4..];
    let perms = format!("{path}/permissions");
    api.ok(&perms, r#"{"permissions":[{"user_id":"owner","level":4},{"user_id":"ada@example.com","display_name":"Ada","level":1}],"next_cursor":null}"#)
        .ok(&format!("{perms}/bob@example.com"), "{}");
    let grants = run(core.workflow_grants(ID)).unwrap();
    run(core.grant_workflow_access(ID, " bob@example.com ")).unwrap();
    let grant_body = api.last_body();
    run(core.revoke_workflow_access(ID, "bob@example.com")).unwrap();
    chk! { run(core.create_workflow_draft("  ", "Do")) => Err(InvalidInput { .. }); }
    eqs! {
        (n1.as_str(), n2.as_str(), copy_name.as_str(), del_m.as_str()) => ("Fix", "Triage (copy 2)", Some("Triage (copy)"), "DELETE");
        (tail[0]["expected_description"].as_str(), tail[2].clone(), tail[3].clone()) => (Some("Old"), json_str(r#"{"description":"Mine"}"#), json_str(&format!(r#"{{"planning_session_id":"{SESSION}"}}"#)));
        (grants.len(), grants[0].display_name.as_str(), grant_body, path_of(&api.writes().pop().unwrap())) => (1, "Ada", json_str(r#"{"user_id":"bob@example.com","level":1}"#), format!("{perms}/bob@example.com"));
    }
}
