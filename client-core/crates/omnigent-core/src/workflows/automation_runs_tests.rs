//! Automation `run-steps` decoding, controls, and `latestStatusText` rules.

use super::*;
use crate::{
    testing::{asserts, eqs},
    workflows::runs::{PlanRunControl, run_control, run_step_actions},
};
use serde_json::{Value, json};
const PLAN: &str = "0123456789abcdef0123456789abcdef";
const SESSION: &str = "fedcba9876543210fedcba9876543210";
fn val(raw: &str) -> Value {
    serde_json::from_str(raw).unwrap()
}
fn entry(pos: i64, step: &str, content: &str) -> JournalEntry {
    JournalEntry::from_value(&json!({"id": format!("s{pos}"), "position": pos, "created_at": 100 + pos, "step": step, "kind": "status", "content": val(content)})).unwrap()
}
fn run_steps(is_current: bool, plan_id: Option<&str>) -> AutomationRunSteps {
    AutomationRunSteps::from_value(&json!({"run_id": "run-1", "plan_id": plan_id, "plan_graph_revision": "graph-1", "is_current": is_current, "workflow_id": PLAN, "plan_name": "Fix the build", "steps": [{"id": "build", "name": "Build", "goal": null, "depends_on": []}, {"id": "test", "name": "Test", "goal": null, "depends_on": ["build"]}], "statuses": [{"id": "s4", "position": 4, "created_at": 104, "step": "build", "kind": "status", "content": {"status": "done", "text": "Built"}}]})).unwrap()
}

#[test]
fn run_steps_decoding_controls_and_latest_status_text() {
    let (runs, next) = run_steps_page(&val(r#"{"runs":[{"run_id":"run-1","plan_id":"0123456789abcdef0123456789abcdef","plan_graph_revision":7,"is_current":true,"workflow_id":null,"plan_name":"  ","steps":[{"id":"a","name":"A","depends_on":[]}],"statuses":[]}],"next_cursor":"run-1"}"#)).unwrap();
    let steps = run_steps(true, Some(PLAN));
    let (working, idle, old) = (
        steps.as_workflow_run(SESSION, 50, true),
        steps.as_workflow_run(SESSION, 50, false),
        run_steps(false, Some(PLAN)).as_workflow_run(SESSION, 50, false),
    );
    let latest = latest_status_text(&[
        entry(4, "explore", r#"{"status":"done","text":"Found it"}"#),
        entry(9, "fix", r#"{"status":"failed","text":"CI is down"}"#),
        entry(6, "test", r#"{"status":"done","text":"Tests pass"}"#),
    ])
    .unwrap();
    let filtered = [
        entry(2, "explore", r#"{"status":"done","text":" Found it "}"#),
        entry(5, "fix", r#"{"status":"started","text":null}"#),
        entry(7, "test", r#"{"status":"done","text":"  "}"#),
        JournalEntry::from_value(&val(
            r#"{"id":"n8","position":8,"created_at":108,"kind":"note","content":{"body":"Note"}}"#,
        ))
        .unwrap(),
        entry(9, "ship", r#"{"status":"paused","text":"Unknown status"}"#),
    ];
    eqs! {
        (next.as_deref(), runs[0].plan_name.as_deref(), runs[0].plan_graph_revision.clone()) => (Some("run-1"), None, Some(GraphRevision::Number(7)));
        (run_control(&working, true, false, true), run_control(&idle, false, false, true), run_step_actions(&idle, false, false, true).len()) => (Some(PlanRunControl::Stop), Some(PlanRunControl::Play), 2);
        (latest.status, latest.labeled()) => (StepStatus::Failed, "Failed: CI is down".into());
        latest_status_text(&filtered).unwrap().labeled() => "Done: Found it";
        latest_status_text(&[entry(3, "ask", r#"{"status":"needs_input","text":"Which branch?"}"#)]).unwrap().labeled() => "Waiting for you: Which branch?";
    }
    asserts! { run_steps_page(&json!({"runs": [{"plan_id": PLAN}]})).is_err(); steps.takes_actions(); !run_steps(false, Some(PLAN)).takes_actions(); !run_steps(true, None).takes_actions(); run_control(&old, false, false, true).is_none(); latest_status_text(&[]).is_none(); }
}
