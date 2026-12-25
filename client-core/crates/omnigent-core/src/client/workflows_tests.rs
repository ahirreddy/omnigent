//! Workflow calls: pagination, draft/clone/delete, plan fallback, run messages, and grants.

#![allow(clippy::too_many_lines, reason = "consolidated test cases")]
use super::super::SessionError::{HttpStatus, InvalidInput, MessageDenied};
use super::super::test_support::{RouteTransport, connected, json_str, path_of, query_value, run};
use crate::http::HttpRequest;
use crate::session_journal::PlanStep;
use crate::workflows::proposal::DescriptionWrite;

const ID: &str = "0123456789abcdef0123456789abcdef";
const SESSION: &str = "fedcba9876543210fedcba9876543210";

fn workflow(name: &str) -> String {
    format!(
        r#"{{"id":"{ID}","object":"workflow","name":"{name}","description":"Rerun","created_at":1,"updated_at":2,"is_draft":false,"viewer_role":"owner","steps":[{{"id":"a","name":"A","goal":null,"depends_on":[]}}]}}"#
    )
}
fn check_q(req: &HttpRequest, key: &str, want: &str) {
    assert_eq!(query_value(req, key).as_deref(), Some(want));
}

#[test]
fn run_messages_journal_and_paginated_reads() {
    let core = connected(RouteTransport::local());
    let api = core.transport();
    let rid = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
    let ev_p = format!("/v1/sessions/{SESSION}/events");
    let j_p = format!("/v1/sessions/{SESSION}/journal");
    let denied = r#"{"queued":false,"denied":true,"reason":"policy"}"#;
    let entry = r#"{"data":[{"id":"e","position":4,"created_at":1,"kind":"note"}]}"#;
    api.queue_ok("POST", &ev_p, [r#"{"queued":false}"#, denied]);
    api.queue(
        "GET",
        &j_p,
        [(200, entry), (400, r#"{"error":{"code":"stale_cursor"}}"#)],
    );
    run(core.send_workflow_run_message(SESSION, rid, "Stop now.")).unwrap();
    assert_eq!(api.last_body()["workflow_run_id"], rid);
    let err = run(core.send_workflow_run_message(SESSION, rid, "Go")).unwrap_err();
    assert_eq!(
        err,
        MessageDenied {
            reason: Some("policy".into())
        }
    );
    assert_eq!(
        run(core.journal_entry_position(SESSION, "entry")).unwrap(),
        Some(5)
    );
    assert_eq!(
        run(core.journal_entry_position(SESSION, "gone")).unwrap(),
        None
    );

    let runs = format!("/v1/workflows/{ID}/runs");
    let sp = format!("/v1/scheduled-tasks/{ID}/run-steps");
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
    );
    api.ok(
        "/v1/workflows/shared",
        format!(r#"{{"data":[{}],"next_cursor":null}}"#, workflow("B")),
    );
    api.ok(&runs, r#"{"data":[],"next_cursor":"older"}"#);
    api.ok(
        &format!("{runs}/{rid}/descendant_runs"),
        r#"{"data":[],"next_cursor":null}"#,
    );
    api.queue_ok("GET", &sp, [pg("r1"), pg("r2")]);
    assert_eq!(
        run(core.workflows(Some("c1")))
            .unwrap()
            .next_cursor
            .as_deref(),
        Some("n")
    );
    assert!(run(core.shared_workflows(None)).unwrap().workflows[0].shared_with_me);
    assert_eq!(
        run(core.workflow(ID)).unwrap_err(),
        HttpStatus { status: 404 }
    );
    assert_eq!(
        run(core.workflow_runs(ID, Some("b1"), Some(SESSION)))
            .unwrap()
            .next_cursor
            .as_deref(),
        Some("older")
    );
    run(core.workflow_run_descendants(ID, rid, SESSION, Some("d1"))).unwrap();
    check_q(&api.taken().pop().unwrap(), "session_id", SESSION);
    let ids: Vec<_> = run(core.automation_run_steps(ID))
        .unwrap()
        .into_iter()
        .map(|x| x.run_id)
        .collect();
    assert_eq!(ids, ["r1", "r2"]);
}

#[test]
fn draft_clone_delete_plan_patches_and_grants() {
    let core = connected(RouteTransport::local());
    let api = core.transport();
    let path = format!("/v1/workflows/{ID}");
    assert!(matches!(
        run(core.create_workflow_draft("  ", "Do")),
        Err(InvalidInput { .. })
    ));
    let responses = [
        (200, workflow("Fix")),
        (409, r#"{"detail":"taken"}"#.into()),
        (200, workflow("Triage (copy 2)")),
    ];
    api.ok(&path, workflow("Triage"))
        .queue("POST", "/v1/workflows", responses);
    assert_eq!(
        run(core.create_workflow_draft(" Fix ", " Rerun "))
            .unwrap()
            .workflow
            .name,
        "Fix"
    );
    assert_eq!(
        run(core.clone_workflow(ID)).unwrap().workflow.name,
        "Triage (copy 2)"
    );
    assert_eq!(api.write_bodies()[1]["name"], "Triage (copy)");
    api.on_ok(
        "DELETE",
        &path,
        format!(r#"{{"id":"{ID}","deleted":true}}"#),
    );
    run(core.delete_workflow(ID)).unwrap();
    assert_eq!(api.writes().pop().unwrap().method, "DELETE");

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
    let extra = r#"{"detail":[{"type":"extra_forbidden","loc":["body","expected_description"]}]}"#
        .to_owned();
    let triage = workflow("Triage");
    api.queue(
        "PATCH",
        &path,
        [
            (422, extra),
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
    assert_eq!(tail[0]["expected_description"], "Old");
    assert_eq!(tail[2], json_str(r#"{"description":"Mine"}"#));
    assert_eq!(
        tail[3],
        json_str(&format!(r#"{{"planning_session_id":"{SESSION}"}}"#))
    );

    let perms = format!("{path}/permissions");
    let list = r#"{"permissions":[{"user_id":"owner","level":4},{"user_id":"ada@example.com","display_name":"Ada","level":1}],"next_cursor":null}"#;
    api.ok(&perms, list)
        .ok(&format!("{perms}/bob@example.com"), "{}");
    let grants = run(core.workflow_grants(ID)).unwrap();
    assert!(grants.len() == 1 && grants[0].display_name == "Ada");
    run(core.grant_workflow_access(ID, " bob@example.com ")).unwrap();
    assert_eq!(
        api.last_body(),
        json_str(r#"{"user_id":"bob@example.com","level":1}"#)
    );
    run(core.revoke_workflow_access(ID, "bob@example.com")).unwrap();
    assert_eq!(
        path_of(&api.writes().pop().unwrap()),
        format!("{perms}/bob@example.com")
    );
}
