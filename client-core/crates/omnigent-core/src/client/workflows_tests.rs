//! Workflow calls: pagination, draft/clone/delete, plan fallback, run messages, and grants.

use super::super::SessionError::{HttpStatus, InvalidInput, MessageDenied};
use super::super::test_support::{RouteTransport, connected, json_str, path_of, query_value, run};
use crate::http::HttpRequest;
use crate::session_journal::PlanStep;
use crate::workflows::proposal::DescriptionWrite;

const ID: &str = "0123456789abcdef0123456789abcdef";
const SESSION: &str = "fedcba9876543210fedcba9876543210";

fn workflow(name: &str) -> String {
    format!(
        r#"{{"id":"{ID}","object":"workflow","name":"{name}","description":"Rerun the suite","created_at":1,"updated_at":2,"is_draft":false,"viewer_role":"owner","steps":[{{"id":"a","name":"A","goal":null,"depends_on":[]}}]}}"#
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
    let jq = [
        (200, entry),
        (200, r#"{"data":[]}"#),
        (400, r#"{"error":{"code":"stale_cursor"}}"#),
    ];
    api.queue_ok("POST", &ev_p, [r#"{"queued":false}"#, denied]);
    api.queue("GET", &j_p, jq);
    run(core.send_workflow_run_message(SESSION, rid, "Stop now.")).unwrap();
    let b = api.last_body();
    assert!(b["workflow_run_id"] == rid && b["type"] == "message");
    assert_eq!(b["data"]["content"][0]["text"], "Stop now.");
    let err = run(core.send_workflow_run_message(SESSION, rid, "Go")).unwrap_err();
    let reason = Some("policy".into());
    assert_eq!(err, MessageDenied { reason });
    let pos = |e| run(core.journal_entry_position(SESSION, e)).unwrap();
    assert_eq!(pos("entry"), Some(5));
    let req = api.taken().pop().unwrap();
    check_q(&req, "order", "desc");
    check_q(&req, "after", "entry");
    assert_eq!((pos("entry"), pos("gone")), (Some(0), None));
    let runs = format!("/v1/workflows/{ID}/runs");
    let sp = format!("/v1/scheduled-tasks/{ID}/run-steps");
    let pg = |id: &str| {
        format!(
            r#"{{"runs":[{{"run_id":"{id}","plan_id":"{ID}","is_current":false,"workflow_id":null,"steps":[{{"id":"a","name":"A","depends_on":[]}}],"statuses":[]}}],"next_cursor":"{id}"}}"#
        )
    };
    let w_a = format!(
        r#"{{"data":[{}],"has_more":true,"next_cursor":"n"}}"#,
        workflow("A")
    );
    let w_b = format!(r#"{{"data":[{}],"next_cursor":null}}"#, workflow("B"));
    let desc_p = format!("{runs}/{rid}/descendant_runs");
    api.ok("/v1/workflows", w_a).ok("/v1/workflows/shared", w_b);
    api.ok(&runs, r#"{"data":[],"next_cursor":"older"}"#);
    api.ok(&desc_p, r#"{"data":[],"next_cursor":null}"#);
    api.queue_ok("GET", &sp, [pg("r1"), pg("r2")]);
    let listed = run(core.workflows(Some("c1"))).unwrap();
    assert_eq!(listed.next_cursor.as_deref(), Some("n"));
    let req = api.taken().pop().unwrap();
    check_q(&req, "limit", "200");
    check_q(&req, "after", "c1");
    assert!(run(core.shared_workflows(None)).unwrap().workflows[0].shared_with_me);
    assert_eq!(
        run(core.workflow(ID)).unwrap_err(),
        HttpStatus { status: 404 }
    );
    let r = run(core.workflow_runs(ID, Some("b1"), Some(SESSION))).unwrap();
    assert_eq!(r.next_cursor.as_deref(), Some("older"));
    run(core.workflow_run_descendants(ID, rid, SESSION, Some("d1"))).unwrap();
    let dreq = api.taken().pop().unwrap();
    check_q(&dreq, "after", "d1");
    check_q(&dreq, "session_id", SESSION);
    let steps = run(core.automation_run_steps(ID)).unwrap();
    let ids: Vec<_> = steps.into_iter().map(|x| x.run_id).collect();
    assert_eq!(ids, ["r1", "r2"], "stops after two pages");
    let all = api.taken();
    let reqs: Vec<_> = all.iter().filter(|r| path_of(r) == sp).collect();
    check_q(reqs[0], "limit", "50");
    check_q(reqs[1], "after", "r1");
}

#[test]
fn draft_clone_delete_plan_patches_and_grants() {
    let core = connected(RouteTransport::local());
    let api = core.transport();
    let path = format!("/v1/workflows/{ID}");
    let blank = run(core.create_workflow_draft("  ", "Do it"));
    assert!(matches!(blank, Err(InvalidInput { .. })));
    assert_eq!(api.writes(), []);
    let (w1, w2) = (workflow("Fix flaky"), workflow("Triage (copy 2)"));
    let responses = [(200, w1), (409, r#"{"detail":"taken"}"#.into()), (200, w2)];
    api.ok(&path, workflow("Triage"))
        .queue("POST", "/v1/workflows", responses);
    let draft_name = run(core.create_workflow_draft(" Fix flaky ", " Rerun "))
        .unwrap()
        .workflow
        .name;
    let clone_name = run(core.clone_workflow(ID)).unwrap().workflow.name;
    assert!(draft_name == "Fix flaky" && clone_name == "Triage (copy 2)");
    let bodies = api.write_bodies();
    let b0 = json_str(r#"{"name":"Fix flaky","description":"Rerun","steps":[]}"#);
    assert!(
        bodies[0] == b0
            && bodies[1]["name"] == "Triage (copy)"
            && bodies[2]["name"] == "Triage (copy 2)"
    );
    let del_ok = format!(r#"{{"id":"{ID}","deleted":true}}"#);
    api.on_ok("DELETE", &path, del_ok);
    run(core.delete_workflow(ID)).unwrap();
    let del = api.writes().pop().unwrap();
    assert!(del.method == "DELETE" && path_of(&del) == path);
    let desc_write = DescriptionWrite {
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
    let pq = [
        (422, extra),
        (200, triage.clone()),
        (200, triage.clone()),
        (200, triage),
    ];
    api.queue("PATCH", &path, pq);
    run(core.save_workflow_plan(ID, &[step], Some(&desc_write))).unwrap();
    run(core.save_workflow_description(ID, " Mine ")).unwrap();
    run(core.set_workflow_planning_session(ID, SESSION)).unwrap();
    let empty_d = run(core.save_workflow_description(ID, " "));
    assert!(matches!(empty_d, Err(InvalidInput { .. })));
    let all = api.write_bodies();
    let plan_bodies = &all[all.len() - 4..];
    assert!(
        plan_bodies[0]["expected_description"] == "Old"
            && plan_bodies[0]["description_source"] == "plan-3"
    );
    let b1 = json_str(r#"{"steps":[{"id":"a","name":"A","goal":"Do A","depends_on":[]}]}"#);
    let b2 = json_str(r#"{"description":"Mine"}"#);
    let b3 = json_str(&format!(r#"{{"planning_session_id":"{SESSION}"}}"#));
    assert_eq!(plan_bodies[1..], [b1, b2, b3]);
    let perms = format!("{path}/permissions");
    let list = r#"{"permissions":[{"user_id":"owner","level":4},{"user_id":"ada@example.com","display_name":"Ada","level":1}],"next_cursor":null}"#;
    api.ok(&perms, list)
        .ok(&format!("{perms}/bob@example.com"), "{}");
    let grants = run(core.workflow_grants(ID)).unwrap();
    assert!(grants.len() == 1 && grants[0].display_name == "Ada");
    run(core.grant_workflow_access(ID, " bob@example.com ")).unwrap();
    let put = api.writes().pop().unwrap();
    let grant_payload = json_str(r#"{"user_id":"bob@example.com","level":1}"#);
    assert!(put.method == "PUT" && api.last_body() == grant_payload);
    run(core.revoke_workflow_access(ID, "bob@example.com")).unwrap();
    let revoke_path = api.write_paths().pop().unwrap();
    assert_eq!(revoke_path, format!("{perms}/bob@example.com"));
}
