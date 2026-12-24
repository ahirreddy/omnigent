//! Saved workflows against `client-core/fixtures/workflows/` and the web's workflow test suites.

use serde_json::{Value, json};

use super::graph::*;
use super::proposal::*;
use super::runs::*;
use super::*;
use crate::automation_triggers::{
    TriggerConfig, TriggerConfigContext, TriggerSource, TriggerWorker, WorkerPlacement,
    empty_trigger_fields, encode_trigger_prompt,
};
use crate::session_journal::tasks::StepState;

const WORKFLOW_ID: &str = "0123456789abcdef0123456789abcdef";

fn fixture(name: &str) -> Value {
    let full = format!(
        "{}/../../fixtures/workflows/{name}.json",
        env!("CARGO_MANIFEST_DIR")
    );
    let text = std::fs::read_to_string(&full).unwrap_or_else(|error| panic!("{full}: {error}"));
    serde_json::from_str(&text).unwrap()
}

fn step(id: &str, depends_on: &[&str]) -> PlanStep {
    PlanStep {
        id: id.to_owned(),
        name: id.to_owned(),
        goal: None,
        depends_on: depends_on.iter().map(|id| (*id).to_owned()).collect(),
    }
}

#[allow(
    clippy::needless_pass_by_value,
    reason = "takes JSON literals from tests"
)]
fn entry(value: Value) -> JournalEntry {
    JournalEntry::from_value(&value).unwrap()
}

fn status(position: i64, step: &str, status: &str, revision: Option<&str>) -> JournalEntry {
    let mut content = json!({"status": status});
    if let Some(revision) = revision {
        content["graph_revision"] = json!(revision);
    }
    entry(json!({
        "id": format!("s{position}"), "position": position, "created_at": 100 + position,
        "step": step, "kind": "status", "content": content,
    }))
}

fn run(progress: RunProgress, status: RunSessionStatus) -> WorkflowRun {
    WorkflowRun {
        id: "c".repeat(32),
        workflow_id: WORKFLOW_ID.to_owned(),
        plan_graph_revision: Some(GraphRevision::Text("graph-0".to_owned())),
        session_id: "a".repeat(32),
        title: "Fix upload".to_owned(),
        started_at: 1_762_900_000,
        is_current: true,
        session_status: status,
        background_work_running: false,
        sandbox_launching: false,
        archived: false,
        progress,
        steps: vec![],
        statuses: vec![],
        workflow_name: Some("Triage".to_owned()),
        started_by: None,
        descendant_runs: vec![],
        descendant_run_count: 0,
        descendant_runs_cursor: None,
        descendant_runs_active: false,
    }
}

const fn progress(done: u32, needs_input: u32, failed: u32) -> RunProgress {
    RunProgress {
        total: 5,
        started: 0,
        done,
        needs_input,
        failed,
    }
}

fn label(run: &WorkflowRun) -> (RunStateKind, String) {
    let state = describe_run(run, is_run_working(run));
    (state.kind, state.label)
}

fn proposal_entry(pos: i64, created_at: i64, steps: &Value, description: &str) -> JournalEntry {
    entry(json!({
        "id": format!("plan-{pos}"), "position": pos, "created_at": created_at, "kind": "plan",
        "content": {"version": 2, "name": "Triage", "steps": steps, "description": description},
    }))
}

#[test]
fn decodes_workflow_detail_pages_and_runs_from_fixtures() {
    let detail = WorkflowDetail::from_value(&fixture("workflow")).unwrap();
    assert_eq!(detail.workflow.id, WORKFLOW_ID);
    assert!(
        !detail.workflow.is_draft
            && detail.workflow.shareable
            && detail.workflow.shared_by().is_none()
    );
    let ids: Vec<&str> = detail.steps.iter().map(|s| s.id.as_str()).collect();
    assert_eq!(ids, ["explore", "rerun", "file"]);

    let draft = WorkflowDetail::from_value(
        &json!({"id": WORKFLOW_ID, "name": "N", "description": "", "steps": []}),
    )
    .unwrap();
    assert!(draft.workflow.is_draft);
    let shared = SavedWorkflow::from_value(&json!({
        "id": WORKFLOW_ID, "name": "T", "description": "", "viewer_role": "viewer", "owner_display_name": "Ada"
    }))
    .unwrap();
    assert_eq!(shared.shared_by().as_deref(), Some("Ada"));
    assert_eq!(
        SavedWorkflow {
            owner_display_name: None,
            ..shared
        }
        .shared_by()
        .as_deref(),
        Some("someone else")
    );

    let row = json!({"id": WORKFLOW_ID, "name": "A", "description": "a"});
    assert_eq!(
        WorkflowPage::from_owned_value(
            &json!({"data": [row], "has_more": true, "last_id": "last", "next_cursor": "next"})
        )
        .unwrap()
        .next_cursor
        .as_deref(),
        Some("next")
    );
    assert_eq!(
        WorkflowPage::from_owned_value(
            &json!({"data": [row], "has_more": true, "last_id": "last"})
        )
        .unwrap()
        .next_cursor
        .as_deref(),
        Some("last")
    );
    assert_eq!(
        WorkflowPage::from_owned_value(
            &json!({"data": [row], "has_more": false, "next_cursor": "next"})
        )
        .unwrap()
        .next_cursor,
        None
    );
    assert!(
        WorkflowPage::from_shared_value(&json!({"data": [row]}))
            .unwrap()
            .workflows[0]
            .shared_with_me
    );

    let runs = WorkflowRunPage::from_value(&fixture("runs")).unwrap();
    assert_eq!(runs.next_cursor.as_deref(), Some("older-runs"));
    assert_eq!(
        runs.runs[0].plan_graph_revision,
        Some(GraphRevision::Text("graph-1".to_owned()))
    );
    assert_eq!(
        runs.runs[0].descendant_runs[0].plan_graph_revision,
        Some(GraphRevision::Number(4))
    );
    assert!(!runs.runs[1].is_current && runs.runs[1].archived);
}

#[test]
fn describes_run_state_precedence_and_working_signals() {
    assert_eq!(
        label(&run(progress(2, 1, 0), RunSessionStatus::Running)),
        (RunStateKind::Waiting, "Waiting for you".to_owned())
    );
    assert_eq!(
        label(&run(progress(5, 0, 0), RunSessionStatus::Idle)),
        (RunStateKind::Done, "Done".to_owned())
    );

    let mut finished = run(
        RunProgress {
            total: 2,
            done: 1,
            failed: 1,
            ..RunProgress::default()
        },
        RunSessionStatus::Idle,
    );
    finished.steps = vec![step("work", &[]), step("report", &["work"])];
    finished.statuses = vec![
        status(1, "work", "failed", Some("graph-0")),
        status(2, "report", "done", Some("graph-0")),
    ];
    assert_eq!(
        label(&finished),
        (RunStateKind::Done, "Finished, 1 failed".to_owned())
    );
    finished.plan_graph_revision = Some(GraphRevision::Number(3));
    assert_eq!(label(&finished).0, RunStateKind::Failed);

    assert_eq!(
        label(&run(progress(2, 0, 1), RunSessionStatus::Running)),
        (RunStateKind::Running, "2 of 5 done".to_owned())
    );
    assert_eq!(
        label(&run(progress(2, 0, 1), RunSessionStatus::Idle)),
        (RunStateKind::Failed, "Failed \u{b7} 2 of 5 done".to_owned())
    );
    assert_eq!(
        label(&run(progress(1, 0, 0), RunSessionStatus::Failed)).1,
        "Session failed \u{b7} 1 of 5 done"
    );
    assert_eq!(
        label(&run(progress(3, 0, 0), RunSessionStatus::Idle)),
        (RunStateKind::Stopped, "3 of 5 done".to_owned())
    );

    let mut active = run(progress(0, 0, 0), RunSessionStatus::Idle);
    active.background_work_running = true;
    assert!(is_run_working(&active) && label(&active).0 == RunStateKind::Running);
    active.background_work_running = false;
    active.sandbox_launching = true;
    assert!(is_run_launching(&active) && is_run_working(&active));
    active.is_current = false;
    assert!(!is_run_working(&active) && describe_run(&active, true).kind == RunStateKind::Stopped);
}

#[test]
fn run_control_starter_visibility_and_descendant_merging() {
    let mut working = run(progress(1, 0, 0), RunSessionStatus::Running);
    working.steps = vec![step("a", &[]), step("b", &["a"])];
    working.statuses = vec![
        status(1, "a", "done", Some("graph-0")),
        status(2, "b", "started", Some("graph-0")),
    ];
    assert_eq!(
        run_control(&working, true, false, true),
        Some(PlanRunControl::Stop)
    );
    assert_eq!(
        run_control(&working, true, true, true),
        Some(PlanRunControl::Stopping)
    );
    assert_eq!(
        run_control(&working, false, false, true),
        Some(PlanRunControl::Play)
    );
    assert_eq!(run_control(&working, true, false, false), None);
    assert_eq!(
        run_control(
            &WorkflowRun {
                archived: true,
                ..working.clone()
            },
            true,
            false,
            true
        ),
        None
    );
    working
        .statuses
        .push(status(3, "b", "done", Some("graph-0")));
    assert_eq!(run_control(&working, false, false, true), None);

    let mut nested = run(progress(0, 0, 0), RunSessionStatus::Idle);
    nested.started_by = Some(RunStarter {
        session_id: "p".repeat(32),
        title: "Parent".into(),
    });
    assert!(run_starter_shown(&nested, Some(&"p".repeat(32))).is_none());
    assert!(run_starter_shown(&nested, Some("other")).is_some());

    let mut first = run(progress(0, 0, 0), RunSessionStatus::Idle);
    first.id = "first".into();
    let mut second = WorkflowRun {
        id: "second".into(),
        ..first.clone()
    };
    nested.descendant_runs = vec![first.clone()];
    first.title = "Renamed".into();
    let merged = merge_descendant_runs(&nested, &[first, second.clone()]);
    assert_eq!((merged.len(), merged[0].title.as_str()), (2, "Renamed"));
    assert!(!descendants_active(&nested, &merged));
    second.progress.needs_input = 1;
    assert!(descendants_active(&nested, &[second]));
    assert_eq!(
        run_glyph_state(RunStateKind::Waiting),
        StepState::NeedsInput
    );
}

#[test]
fn search_cloning_messages_and_trigger_workflow_matching() {
    let wf = |name: &str, description: &str, is_draft: bool| SavedWorkflow {
        id: WORKFLOW_ID.into(),
        name: name.into(),
        description: description.into(),
        is_draft,
        shared_with_me: false,
        owner_display_name: None,
        shareable: true,
        created_at: 0,
        updated_at: 0,
    };
    let all = [
        wf("Triage flaky", "Rerun suite", false),
        wf("Notes", "Draft PRs", true),
    ];
    assert_eq!(
        (
            matching_workflows(&all, "RERUN").len(),
            runnable_workflows(&all, "").len()
        ),
        (1, 1)
    );
    assert_eq!(runnable_workflows(&all, "suite"), []);
    assert!(workflow_name_taken(&["Triage".to_owned()], " Triage "));
    assert_eq!(
        (
            clone_name("Triage", 1).as_str(),
            clone_name(&"x".repeat(80), 12).chars().count()
        ),
        ("Triage (copy)", 80)
    );

    let msg = saved_workflow_message("$", WORKFLOW_ID, "Triage \"flaky\"", " Upload ", false);
    assert_eq!(
        parse_saved_workflow_run(&msg),
        Some(SavedWorkflowRun {
            id: WORKFLOW_ID.into(),
            name: "Triage \"flaky\"".into(),
            details: "Upload".into()
        })
    );
    assert_eq!(parse_saved_workflow_run("/workflow Add retries"), None);
    assert!(
        run_saved_workflow_prompt(WORKFLOW_ID, "Triage", "PROJ-12", true)
            .ends_with(REVIEW_PLAN_FIRST)
    );
    assert!(workflow_message("/", "Flag", true).contains(REVIEW_PLAN_FIRST));
    assert!(save_workflow_message("$", "Triage").starts_with("$save-workflow "));
    let mut detail = WorkflowDetail::from_value(&fixture("workflow")).unwrap();
    assert!(edit_workflow_plan_prompt(&detail).contains("sys_workflow_load"));
    detail.steps.clear();
    assert!(edit_workflow_plan_prompt(&detail).starts_with("Help me design"));

    assert!(
        prompt_runs_workflow(&msg, WORKFLOW_ID) && !prompt_runs_workflow(&msg, &"b".repeat(32))
    );
    let mut fields = empty_trigger_fields(TriggerSource::Jira);
    fields.scope = "ES".into();
    fields.instructions = msg;
    let trigger = encode_trigger_prompt(
        &TriggerConfig {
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
        },
        &TriggerConfigContext {
            session_link: "https://example.com/c/s".into(),
            polling_interval_minutes: None,
            task_session_title: None,
            message_max_chars: None,
            workflow_ids: false,
        },
    );
    assert!(prompt_runs_workflow(&trigger, WORKFLOW_ID));
}

#[test]
#[allow(clippy::too_many_lines, reason = "consolidated scenario test")]
fn plan_proposals_track_description_source_and_edits() {
    let mut workflow = WorkflowDetail::from_value(&fixture("workflow")).unwrap();
    let steps = json!([{"id": "explore", "name": "Explore", "depends_on": []}]);
    let proposal = plan_proposal(
        &workflow,
        &[proposal_entry(3, 1_762_900_600, &steps, "Rerun twice.")],
        SourcePosition::Unknown,
    )
    .unwrap();
    assert!(proposal.has_changes);
    assert_eq!(
        plan_save_description(&workflow, &proposal, false)
            .unwrap()
            .description,
        workflow.workflow.description
    );
    assert_eq!(
        plan_save_description(&workflow, &proposal, true)
            .unwrap()
            .description,
        "Rerun twice."
    );
    let stale = plan_proposal(
        &workflow,
        &[proposal_entry(3, 1_762_900_100, &steps, "Old.")],
        SourcePosition::Unknown,
    )
    .unwrap();
    assert!(stale.has_changes && stale.proposed_description.is_none());

    let same = proposal_entry(
        1,
        1_762_900_600,
        &steps_json(&workflow.steps),
        &workflow.workflow.description,
    );
    assert!(
        !plan_proposal(&workflow, &[same], SourcePosition::Unknown)
            .unwrap()
            .has_changes
    );
    assert!(
        !plan_proposal(
            &workflow,
            &[proposal_entry(2, 1_762_900_700, &json!([]), "X")],
            SourcePosition::Unknown
        )
        .unwrap()
        .has_changes
    );

    workflow.description_source = Some("plan-2".into());
    let plan = proposal_entry(5, 1, &steps, "New words.");
    assert_eq!(
        description_source_to_place(&workflow, std::slice::from_ref(&plan)).as_deref(),
        Some("plan-2")
    );
    assert_eq!(
        plan_proposal(
            &workflow,
            std::slice::from_ref(&plan),
            SourcePosition::At(4)
        )
        .unwrap()
        .proposed_description
        .as_deref(),
        Some("New words.")
    );
    for pos in [
        SourcePosition::Unknown,
        SourcePosition::At(6),
        SourcePosition::Elsewhere,
    ] {
        assert_eq!(
            plan_proposal(&workflow, std::slice::from_ref(&plan), pos)
                .unwrap()
                .proposed_description,
            None
        );
    }
    assert_eq!(description_edit("  ", "Now", None), DescriptionEdit::Blank);
    assert_eq!(
        description_edit(" Now ", "Now", None),
        DescriptionEdit::KeepCurrent
    );
    assert_eq!(
        description_edit("Proposed", "Now", Some("Proposed")),
        DescriptionEdit::UseProposed
    );
    assert_eq!(
        description_edit(" Mine ", "Now", Some("Proposed")),
        DescriptionEdit::Write("Mine".to_owned())
    );
}

#[test]
fn graph_layout_centers_rows_reduces_transitive_edges_and_survives_cycles() {
    let layout = layout_steps(&[
        step("explore", &[]),
        step("fix", &["explore"]),
        step("docs", &["explore"]),
        step("pr", &["fix", "docs"]),
    ]);
    assert_eq!((layout.rows, layout.columns), (3, 2));
    let place = |id: &str| {
        let node = layout.nodes.iter().find(|node| node.id == id).unwrap();
        (node.number, node.row, node.half_column)
    };
    assert_eq!(
        (place("explore"), place("fix"), place("docs"), place("pr")),
        ((1, 0, 1), (2, 1, 0), (3, 1, 2), (4, 2, 1))
    );
    assert_eq!(
        layout_steps(&[step("a", &["ghost"]), step("b", &["a"])])
            .edges
            .len(),
        1
    );
    assert_eq!(
        layout_steps(&[step("a", &["b"]), step("b", &["a"])])
            .edges
            .len(),
        2
    );

    let redundant = vec![
        step("explore", &[]),
        step("reproduce", &["explore"]),
        step("fix", &["explore", "reproduce", "reproduce"]),
        step("history", &["explore", "reproduce"]),
        step("pr", &["explore", "reproduce", "fix", "history"]),
    ];
    let expected = [
        "explore->reproduce",
        "fix->pr",
        "history->pr",
        "reproduce->fix",
        "reproduce->history",
    ];
    for ordered in [redundant.clone(), redundant.iter().rev().cloned().collect()] {
        let mut edges: Vec<String> = layout_steps(&ordered)
            .edges
            .iter()
            .map(|e| format!("{}->{}", e.from, e.to))
            .collect();
        edges.sort_unstable();
        assert_eq!(edges, expected);
    }
    assert_eq!(
        steps_json(&[step("b", &["a"])]),
        json!([{"id": "b", "name": "b", "goal": null, "depends_on": ["a"]}])
    );
}
