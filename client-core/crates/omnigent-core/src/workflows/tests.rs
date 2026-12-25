//! Saved workflows against `client-core/fixtures/workflows/`.

#![allow(clippy::too_many_lines, reason = "consolidated test cases")]
use super::graph::*;
use super::proposal::*;
use super::runs::*;
use super::*;
use crate::automation_triggers::{
    TriggerConfig, TriggerConfigContext, TriggerSource, TriggerWorker, WorkerPlacement,
    empty_trigger_fields, encode_trigger_prompt,
};
use crate::session_journal::tasks::StepState;
use crate::testing::{asserts, eqs, for_cases};
use serde_json::{Value, json};
type Rk = RunStateKind;
type Rs = RunSessionStatus;
type Pc = PlanRunControl;
type De = DescriptionEdit;
type Sp = SourcePosition;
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
fn prop_entry(pos: i64, at: i64, plan_steps: &Value, desc: &str) -> JournalEntry {
    JournalEntry::from_value(&json!({"id": format!("plan-{pos}"), "position": pos, "created_at": at, "kind": "plan", "content": {"version": 2, "name": "Triage", "steps": plan_steps, "description": desc}})).unwrap()
}

#[test]
fn decodes_workflow_fixtures_and_lays_out_graphs() {
    let detail = WorkflowDetail::from_value(&fixture("workflow")).unwrap();
    let wf = &detail.workflow;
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
        (wf.id.as_str(), detail.steps.iter().map(|s| s.id.as_str()).collect::<Vec<_>>()) => (WORKFLOW_ID, vec!["explore", "rerun", "file"]);
        SavedWorkflow::from_value(&json!({"id": WORKFLOW_ID, "name": "T", "description": "", "viewer_role": "viewer", "owner_display_name": "Ada"})).unwrap().shared_by().as_deref() => Some("Ada");
        WorkflowPage::from_owned_value(&json!({"data": [&row], "has_more": true, "last_id": "last"})).unwrap().next_cursor.as_deref() => Some("last");
        (runs.next_cursor.as_deref(), runs.runs[0].plan_graph_revision.clone(), runs.runs[0].descendant_runs[0].plan_graph_revision.clone()) => (Some("older-runs"), Some(GraphRevision::Text("graph-1".into())), Some(GraphRevision::Number(4)));
        (layout.rows, layout.columns, layout_steps(&steps("a:ghost;b:a")).edges.len(), layout_steps(&steps("a:b;b:a")).edges.len()) => (3, 2, 1, 2);
    }
}

#[test]
fn run_states_controls_descendants_and_matching() {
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
    let msg = saved_workflow_message("$", WORKFLOW_ID, "Triage \"flaky\"", " Upload ", false);
    let parsed = parse_saved_workflow_run(&msg).unwrap();
    let mut fields = empty_trigger_fields(TriggerSource::Jira);
    (fields.scope, fields.instructions) = ("ES".into(), msg.clone());
    let cfg = TriggerConfig {
        source: TriggerSource::Jira,
        fields,
        task_session: false,
        worker: TriggerWorker {
            placement: WorkerPlacement::SameHost,
            agent_id: None,
            model: String::new(),
            effort: String::new(),
            permission_mode: String::new(),
        },
    };
    let ctx = TriggerConfigContext {
        session_link: "https://example.com/c/s".into(),
        polling_interval_minutes: None,
        task_session_title: None,
        message_max_chars: None,
        workflow_ids: false,
    };
    asserts! {
        !active_before; descendants_active(&work, &[second]);
        prompt_runs_workflow(&msg, WORKFLOW_ID); !prompt_runs_workflow(&msg, &"b".repeat(32));
        prompt_runs_workflow(&encode_trigger_prompt(&cfg, &ctx), WORKFLOW_ID);
    }
    eqs! {
        (describe_run(&fin, false).kind, run_control(&work, true, false, true), run_control(&work, false, false, true), run_control(&work, true, false, false)) => (Rk::Done, Some(Pc::Stop), Some(Pc::Play), None);
        (merged.len(), merged[0].title.as_str(), run_glyph_state(Rk::Waiting), parsed.id.as_str(), parsed.details.as_str()) => (2, "Renamed", StepState::NeedsInput, WORKFLOW_ID, "Upload");
    }
}

#[test]
fn plan_proposals_and_description_edits() {
    let mut wf = WorkflowDetail::from_value(&fixture("workflow")).unwrap();
    let one = val(r#"[{"id":"explore","name":"Explore","depends_on":[]}]"#);
    let prop = plan_proposal(
        &wf,
        &[prop_entry(3, 1_762_900_600, &one, "Rerun twice.")],
        Sp::Unknown,
    )
    .unwrap();
    let saved_desc = plan_save_description(&wf, &prop, true).unwrap().description;
    let old_prop = plan_proposal(
        &wf,
        &[prop_entry(3, 1_762_900_100, &one, "Old.")],
        Sp::Unknown,
    )
    .unwrap();
    let same = plan_proposal(
        &wf,
        &[prop_entry(
            1,
            1_762_900_600,
            &steps_json(&wf.steps),
            &wf.workflow.description,
        )],
        Sp::Unknown,
    )
    .unwrap();
    wf.description_source = Some("plan-2".into());
    let plan = [prop_entry(5, 1, &one, "New words.")];
    for_cases! { (pos, want) in { (Sp::At(4), Some("New words.")); (Sp::Unknown, None); (Sp::At(6), None); } {
        assert_eq!(plan_proposal(&wf, &plan, pos).unwrap().proposed_description.as_deref(), want);
    }}
    for_cases! { (input, prop_desc, want) in {
        ("  ", None, De::Blank); (" Now ", None, De::KeepCurrent);
        ("Proposed", Some("Proposed"), De::UseProposed); (" Mine ", Some("Proposed"), De::Write("Mine".into()));
    } { assert_eq!(description_edit(input, "Now", prop_desc), want); }}
    asserts! { prop.has_changes; old_prop.proposed_description.is_none(); !same.has_changes; }
    eqs! { (saved_desc.as_str(), description_source_to_place(&wf, &plan).as_deref()) => ("Rerun twice.", Some("plan-2")); }
}
