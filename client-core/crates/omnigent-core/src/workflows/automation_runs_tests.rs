//! Automation `run-steps` decoding, controls, and `latestStatusText` rules.

use serde_json::{Value, json};

use super::*;
use crate::workflows::runs::{PlanRunControl, run_control, run_step_actions};

const PLAN: &str = "0123456789abcdef0123456789abcdef";
const SESSION: &str = "fedcba9876543210fedcba9876543210";

fn status_entry(position: i64, step: &str, content: &Value) -> Value {
    json!({
        "id": format!("s{position}"), "position": position, "created_at": 100 + position,
        "step": step, "kind": "status", "content": content,
    })
}

fn run_steps(is_current: bool, plan_id: Option<&str>) -> AutomationRunSteps {
    AutomationRunSteps::from_value(&json!({
        "run_id": "run-1", "plan_id": plan_id, "plan_graph_revision": "graph-1",
        "is_current": is_current, "workflow_id": PLAN, "plan_name": "Fix the build",
        "steps": [
            {"id": "build", "name": "Build", "goal": null, "depends_on": []},
            {"id": "test", "name": "Test", "goal": null, "depends_on": ["build"]},
        ],
        "statuses": [status_entry(4, "build", &json!({"status": "done", "text": "Built"}))],
    }))
    .unwrap()
}

#[test]
fn decodes_run_steps_page_and_derives_workflow_run_controls() {
    let (runs, next) = run_steps_page(&json!({
        "runs": [{
            "run_id": "run-1", "plan_id": PLAN, "plan_graph_revision": 7, "is_current": true,
            "workflow_id": null, "plan_name": "  ",
            "steps": [{"id": "a", "name": "A", "depends_on": []}], "statuses": [],
        }],
        "next_cursor": "run-1",
    }))
    .unwrap();
    assert_eq!(next.as_deref(), Some("run-1"));
    assert_eq!(runs[0].plan_graph_revision, Some(GraphRevision::Number(7)));
    assert_eq!(runs[0].plan_name, None);
    assert!(run_steps_page(&json!({"runs": [{"plan_id": PLAN}]})).is_err());

    let steps = run_steps(true, Some(PLAN));
    assert!(
        steps.takes_actions()
            && !run_steps(false, Some(PLAN)).takes_actions()
            && !run_steps(true, None).takes_actions()
    );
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
    assert_eq!(
        run_control(
            &run_steps(false, Some(PLAN)).as_workflow_run(SESSION, 50, false),
            false,
            false,
            true
        ),
        None
    );
}

#[test]
fn latest_status_text_picks_newest_non_empty_known_status() {
    let decode = |vals: &[Value]| {
        vals.iter()
            .map(|v| JournalEntry::from_value(v).unwrap())
            .collect::<Vec<_>>()
    };
    let ordered = decode(&[
        status_entry(4, "explore", &json!({"status": "done", "text": "Found it"})),
        status_entry(9, "fix", &json!({"status": "failed", "text": "CI is down"})),
        status_entry(6, "test", &json!({"status": "done", "text": "Tests pass"})),
    ]);
    let latest = latest_status_text(&ordered).unwrap();
    assert_eq!(latest.status, StepStatus::Failed);
    assert_eq!(latest.labeled(), "Failed: CI is down");

    let filtered = decode(&[
        status_entry(
            2,
            "explore",
            &json!({"status": "done", "text": " Found it "}),
        ),
        status_entry(5, "fix", &json!({"status": "started", "text": null})),
        status_entry(7, "test", &json!({"status": "done", "text": "  "})),
        json!({"id": "n8", "position": 8, "created_at": 108, "kind": "note", "content": {"body": "Note"}}),
        status_entry(
            9,
            "ship",
            &json!({"status": "paused", "text": "Unknown status"}),
        ),
    ]);
    assert_eq!(
        latest_status_text(&filtered).unwrap().labeled(),
        "Done: Found it"
    );
    assert_eq!(latest_status_text(&[]), None);
    let waiting = decode(&[status_entry(
        3,
        "ask",
        &json!({"status": "needs_input", "text": "Which branch?"}),
    )]);
    assert_eq!(
        latest_status_text(&waiting).unwrap().labeled(),
        "Waiting for you: Which branch?"
    );
}
