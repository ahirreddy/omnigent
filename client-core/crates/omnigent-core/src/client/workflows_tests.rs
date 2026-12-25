//! Workflow reads and run messages used by Chat's Tasks tab and Composer.

use super::super::test_support::prelude::*;
use SessionError::MessageDenied;

const ID: &str = "0123456789abcdef0123456789abcdef";
const SESSION: &str = "fedcba9876543210fedcba9876543210";

fn workflow(name: &str) -> String {
    format!(
        r#"{{"id":"{ID}","object":"workflow","name":"{name}","description":"Rerun","created_at":1,"updated_at":2,"is_draft":false,"viewer_role":"owner"}}"#
    )
}

#[test]
fn run_messages_and_paginated_reads() {
    let core = core_local();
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
    run(core.send_workflow_run_message(SESSION, rid, "Stop now.")).unwrap();
    let sent_rid = api.last_body()["workflow_run_id"].clone();
    let denied = run(core.send_workflow_run_message(SESSION, rid, "Go")).unwrap_err();
    let runs = format!("/v1/workflows/{ID}/runs");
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
    );
    let wf_cur = run(core.workflows(Some("c1"))).unwrap().next_cursor;
    assert!(run(core.shared_workflows(None)).unwrap().workflows[0].shared_with_me);
    let run_cur = run(core.workflow_runs(ID, Some("b1"), Some(SESSION)))
        .unwrap()
        .next_cursor;
    run(core.workflow_run_descendants(ID, rid, SESSION, Some("d1"))).unwrap();
    let desc_sess = query_value(&api.taken().pop().unwrap(), "session_id");
    eqs! {
        (sent_rid.as_str(), denied) => (Some(rid), MessageDenied { reason: Some("policy".into()) });
        (wf_cur.as_deref(), run_cur.as_deref(), desc_sess.as_deref()) => (Some("n"), Some("older"), Some(SESSION));
    }
}
