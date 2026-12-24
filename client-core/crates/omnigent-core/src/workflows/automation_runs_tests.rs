//! Automation `run-steps` decoding, controls, and `latestStatusText` rules.

use serde_json::{Value, json};

use super::*;
use crate::workflows::runs::{PlanRunControl, run_control, run_step_actions};

const PLAN: &str = "0123456789abcdef0123456789abcdef";
const SESSION: &str = "fedcba9876543210fedcba9876543210";

fn val(raw: &str) -> Value {
    serde_json::from_str(raw).unwrap()
}

fn entry(pos: i64, step: &str, content: &str) -> JournalEntry {
    let raw = json!({"id": format!("s{pos}"), "position": pos, "created_at": 100 + pos, "step": step, "kind": "status", "content": val(content)});
    JournalEntry::from_value(&raw).unwrap()
}

fn run_steps(is_current: bool, plan_id: Option<&str>) -> AutomationRunSteps {
    let raw = json!({"run_id": "run-1", "plan_id": plan_id, "plan_graph_revision": "graph-1", "is_current": is_current, "workflow_id": PLAN, "plan_name": "Fix the build", "steps": [{"id": "build", "name": "Build", "goal": null, "depends_on": []}, {"id": "test", "name": "Test", "goal": null, "depends_on": ["build"]}], "statuses": [{"id": "s4", "position": 4, "created_at": 104, "step": "build", "kind": "status", "content": {"status": "done", "text": "Built"}}]});
    AutomationRunSteps::from_value(&raw).unwrap()
}

#[test]
fn run_steps_decoding_controls_and_latest_status_text() {
    let wire = r#"{"runs":[{"run_id":"run-1","plan_id":"0123456789abcdef0123456789abcdef","plan_graph_revision":7,"is_current":true,"workflow_id":null,"plan_name":"  ","steps":[{"id":"a","name":"A","depends_on":[]}],"statuses":[]}],"next_cursor":"run-1"}"#;
    let (runs, next) = run_steps_page(&val(wire)).unwrap();
    assert!(next.as_deref() == Some("run-1") && runs[0].plan_name.is_none());
    assert_eq!(runs[0].plan_graph_revision, Some(GraphRevision::Number(7)));
    assert!(run_steps_page(&json!({"runs": [{"plan_id": PLAN}]})).is_err());
    let steps = run_steps(true, Some(PLAN));
    assert!(steps.takes_actions() && !run_steps(false, Some(PLAN)).takes_actions());
    assert!(!run_steps(true, None).takes_actions());
    let working = steps.as_workflow_run(SESSION, 50, true);
    assert_eq!(
        run_control(&working, true, false, true),
        Some(PlanRunControl::Stop)
    );
    let idle = steps.as_workflow_run(SESSION, 50, false);
    assert_eq!(
        run_control(&idle, false, false, true),
        Some(PlanRunControl::Play)
    );
    assert_eq!(run_step_actions(&idle, false, false, true).len(), 2);
    let old = run_steps(false, Some(PLAN)).as_workflow_run(SESSION, 50, false);
    assert!(run_control(&old, false, false, true).is_none());

    let ordered = [
        entry(4, "explore", r#"{"status":"done","text":"Found it"}"#),
        entry(9, "fix", r#"{"status":"failed","text":"CI is down"}"#),
        entry(6, "test", r#"{"status":"done","text":"Tests pass"}"#),
    ];
    let latest = latest_status_text(&ordered).unwrap();
    assert!(latest.status == StepStatus::Failed && latest.labeled() == "Failed: CI is down");
    let note_raw =
        r#"{"id":"n8","position":8,"created_at":108,"kind":"note","content":{"body":"Note"}}"#;
    let filtered = [
        entry(2, "explore", r#"{"status":"done","text":" Found it "}"#),
        entry(5, "fix", r#"{"status":"started","text":null}"#),
        entry(7, "test", r#"{"status":"done","text":"  "}"#),
        JournalEntry::from_value(&val(note_raw)).unwrap(),
        entry(9, "ship", r#"{"status":"paused","text":"Unknown status"}"#),
    ];
    assert_eq!(
        latest_status_text(&filtered).unwrap().labeled(),
        "Done: Found it"
    );
    assert!(latest_status_text(&[]).is_none());
    let ask = r#"{"status":"needs_input","text":"Which branch?"}"#;
    let wait = [entry(3, "ask", ask)];
    assert_eq!(
        latest_status_text(&wait).unwrap().labeled(),
        "Waiting for you: Which branch?"
    );
}
