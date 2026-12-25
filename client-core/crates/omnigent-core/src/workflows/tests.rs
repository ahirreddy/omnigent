//! Saved workflow graphs and run state helpers used by Chat's Tasks tab and Composer.

use super::graph::*;
use super::runs::*;
use super::*;
use crate::session_journal::tasks::StepState;
use crate::testing::{asserts, eqs, for_cases};
use serde_json::{Value, json};

type Rk = RunStateKind;
type Rs = RunSessionStatus;
type Pc = PlanRunControl;

const WORKFLOW_ID: &str = "0123456789abcdef0123456789abcdef";

fn val(raw: &str) -> Value {
    serde_json::from_str(raw).unwrap()
}

fn fixture(name: &str) -> Value {
    let full = format!(
        "{}/../../fixtures/workflows/{name}.json",
        env!("CARGO_MANIFEST_DIR")
    );
    val(&std::fs::read_to_string(&full).unwrap_or_else(|e| panic!("{full}: {e}")))
}

fn steps(spec: &str) -> Vec<PlanStep> {
    spec.split(';')
        .map(|part| {
            let (id, deps) = part.split_once(':').unwrap_or((part, ""));
            PlanStep {
                id: id.into(),
                name: id.into(),
                goal: None,
                depends_on: deps
                    .split(',')
                    .filter(|d| !d.is_empty())
                    .map(str::to_owned)
                    .collect(),
            }
        })
        .collect()
}

fn status(pos: i64, step: &str, state: &str) -> JournalEntry {
    JournalEntry::from_value(&json!({"id": format!("s{pos}"), "position": pos, "created_at": 100 + pos, "step": step, "kind": "status", "content": {"status": state, "graph_revision": "graph-0"}})).unwrap()
}

fn run(done: u32, needs_input: u32, failed: u32, session_status: Rs) -> WorkflowRun {
    let mut item = WorkflowRun::from_value(&val(r#"{"id":"cccccccccccccccccccccccccccccccc","session_id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","workflow_id":"0123456789abcdef0123456789abcdef","plan_graph_revision":"graph-0","title":"Fix upload","started_at":1762900000,"is_current":true,"workflow_name":"Triage"}"#)).unwrap();
    (
        item.progress.total,
        item.progress.done,
        item.progress.needs_input,
        item.progress.failed,
        item.session_status,
    ) = (5, done, needs_input, failed, session_status);
    item
}

#[test]
fn decodes_workflow_fixtures_and_lays_out_graphs() {
    let wf = SavedWorkflow::from_value(&fixture("workflow")).unwrap();
    let row = json!({"id": WORKFLOW_ID, "name": "A", "description": "a"});
    let runs = WorkflowRunPage::from_value(&fixture("runs")).unwrap();
    let layout = layout_steps(&steps("explore;fix:explore;docs:explore;pr:fix,docs"));
    let red = steps(
        "explore;reproduce:explore;fix:explore,reproduce;history:explore,reproduce;pr:explore,reproduce,fix,history",
    );
    let rev: Vec<_> = red.iter().rev().cloned().collect();
    for ordered in [red.as_slice(), rev.as_slice()] {
        let mut got: Vec<_> = layout_steps(ordered)
            .edges
            .into_iter()
            .map(|e| format!("{}->{}", e.from, e.to))
            .collect();
        got.sort_unstable();
        assert_eq!(
            got,
            [
                "explore->reproduce",
                "fix->pr",
                "history->pr",
                "reproduce->fix",
                "reproduce->history"
            ]
        );
    }
    asserts! { !wf.is_draft; wf.shareable; wf.shared_by().is_none(); WorkflowPage::from_shared_value(&json!({"data": [&row]})).unwrap().workflows[0].shared_with_me; }
    eqs! {
        wf.id.as_str() => WORKFLOW_ID;
        SavedWorkflow::from_value(&json!({"id": WORKFLOW_ID, "name": "T", "description": "", "viewer_role": "viewer", "owner_display_name": "Ada"})).unwrap().shared_by().as_deref() => Some("Ada");
        WorkflowPage::from_owned_value(&json!({"data": [&row], "has_more": true, "last_id": "last"})).unwrap().next_cursor.as_deref() => Some("last");
        (runs.next_cursor.as_deref(), runs.runs[0].plan_graph_revision.clone(), runs.runs[0].descendant_runs[0].plan_graph_revision.clone()) => (Some("older-runs"), Some(GraphRevision::Text("graph-1".into())), Some(GraphRevision::Number(4)));
        (layout.rows, layout.columns, layout_steps(&steps("a:ghost;b:a")).edges.len(), layout_steps(&steps("a:b;b:a")).edges.len()) => (3, 2, 1, 2);
    }
}

#[test]
fn run_states_controls_and_descendants() {
    for_cases! { (dn, ni, fl, sess, kind) in {
        (2, 1, 0, Rs::Running, Rk::Waiting); (5, 0, 0, Rs::Idle, Rk::Done);
        (2, 0, 1, Rs::Running, Rk::Running); (2, 0, 1, Rs::Idle, Rk::Failed); (3, 0, 0, Rs::Idle, Rk::Stopped);
    } { let r = run(dn, ni, fl, sess); assert_eq!(describe_run(&r, is_run_working(&r)).kind, kind); }}
    let mut fin = run(1, 0, 1, Rs::Idle);
    (fin.progress.total, fin.steps, fin.statuses) = (
        2,
        steps("work;report:work"),
        vec![status(1, "work", "failed"), status(2, "report", "done")],
    );
    let mut work = run(1, 0, 0, Rs::Running);
    (work.steps, work.statuses) = (
        steps("a;b:a"),
        vec![status(1, "a", "done"), status(2, "b", "started")],
    );
    let (mut first, mut second) = (run(0, 0, 0, Rs::Idle), run(0, 0, 0, Rs::Idle));
    (first.id, second.id) = ("first".into(), "second".into());
    work.descendant_runs = vec![first.clone()];
    first.title = "Renamed".into();
    let merged = merge_descendant_runs(&work, &[first, second.clone()]);
    let active_before = descendants_active(&work, &merged);
    second.progress.needs_input = 1;
    asserts! { !active_before; descendants_active(&work, &[second]); }
    eqs! {
        (describe_run(&fin, false).kind, run_control(&work, true, false, true), run_control(&work, false, false, true), run_control(&work, true, false, false)) => (Rk::Done, Some(Pc::Stop), Some(Pc::Play), None);
        (merged.len(), merged[0].title.as_str(), run_glyph_state(Rk::Waiting)) => (2, "Renamed", StepState::NeedsInput);
    }
}
