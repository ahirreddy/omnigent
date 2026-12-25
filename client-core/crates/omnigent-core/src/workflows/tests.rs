//! Saved workflows against `client-core/fixtures/workflows/`.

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
            let depends_on = deps
                .split(',')
                .filter(|d| !d.is_empty())
                .map(str::to_owned)
                .collect();
            PlanStep {
                id: id.into(),
                name: id.into(),
                goal: None,
                depends_on,
            }
        })
        .collect()
}
fn status(pos: i64, step: &str, state: &str) -> JournalEntry {
    let raw = json!({"id": format!("s{pos}"), "position": pos, "created_at": 100 + pos, "step": step, "kind": "status", "content": {"status": state, "graph_revision": "graph-0"}});
    JournalEntry::from_value(&raw).unwrap()
}
fn run(done: u32, needs_input: u32, failed: u32, session_status: Rs) -> WorkflowRun {
    let raw = r#"{"id":"cccccccccccccccccccccccccccccccc","session_id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","workflow_id":"0123456789abcdef0123456789abcdef","plan_graph_revision":"graph-0","title":"Fix upload","started_at":1762900000,"is_current":true,"workflow_name":"Triage"}"#;
    let mut item = WorkflowRun::from_value(&val(raw)).unwrap();
    (item.progress.total, item.progress.done) = (5, done);
    (
        item.progress.needs_input,
        item.progress.failed,
        item.session_status,
    ) = (needs_input, failed, session_status);
    item
}
fn prop_entry(pos: i64, at: i64, plan_steps: &Value, desc: &str) -> JournalEntry {
    let content = json!({"version": 2, "name": "Triage", "steps": plan_steps, "description": desc});
    let raw = json!({"id": format!("plan-{pos}"), "position": pos, "created_at": at, "kind": "plan", "content": content});
    JournalEntry::from_value(&raw).unwrap()
}

#[test]
fn decodes_workflow_fixtures_and_lays_out_graphs() {
    let detail = WorkflowDetail::from_value(&fixture("workflow")).unwrap();
    let wf = &detail.workflow;
    assert!(wf.id == WORKFLOW_ID && !wf.is_draft && wf.shareable && wf.shared_by().is_none());
    let ids: Vec<_> = detail.steps.iter().map(|s| s.id.as_str()).collect();
    assert_eq!(ids, ["explore", "rerun", "file"]);
    let raw = json!({"id": WORKFLOW_ID, "name": "T", "description": "", "viewer_role": "viewer", "owner_display_name": "Ada"});
    assert_eq!(
        SavedWorkflow::from_value(&raw)
            .unwrap()
            .shared_by()
            .as_deref(),
        Some("Ada")
    );
    let row = json!({"id": WORKFLOW_ID, "name": "A", "description": "a"});
    assert_eq!(
        WorkflowPage::from_owned_value(
            &json!({"data": [&row], "has_more": true, "last_id": "last"})
        )
        .unwrap()
        .next_cursor
        .as_deref(),
        Some("last")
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
        Some(GraphRevision::Text("graph-1".into()))
    );
    assert_eq!(
        runs.runs[0].descendant_runs[0].plan_graph_revision,
        Some(GraphRevision::Number(4))
    );

    let layout = layout_steps(&steps("explore;fix:explore;docs:explore;pr:fix,docs"));
    assert_eq!((layout.rows, layout.columns), (3, 2));
    assert_eq!(layout_steps(&steps("a:ghost;b:a")).edges.len(), 1);
    assert_eq!(layout_steps(&steps("a:b;b:a")).edges.len(), 2);
    let spec = "explore;reproduce:explore;fix:explore,reproduce;history:explore,reproduce;pr:explore,reproduce,fix,history";
    let red = steps(spec);
    let rev: Vec<_> = red.iter().rev().cloned().collect();
    let want = [
        "explore->reproduce",
        "fix->pr",
        "history->pr",
        "reproduce->fix",
        "reproduce->history",
    ];
    for ordered in [red.as_slice(), rev.as_slice()] {
        let mut got: Vec<_> = layout_steps(ordered)
            .edges
            .into_iter()
            .map(|e| format!("{}->{}", e.from, e.to))
            .collect();
        got.sort_unstable();
        assert_eq!(got, want);
    }
}

#[test]
fn run_states_controls_descendants_and_matching() {
    for (dn, ni, fl, sess, kind) in [
        (2, 1, 0, Rs::Running, Rk::Waiting),
        (5, 0, 0, Rs::Idle, Rk::Done),
        (2, 0, 1, Rs::Running, Rk::Running),
        (2, 0, 1, Rs::Idle, Rk::Failed),
        (3, 0, 0, Rs::Idle, Rk::Stopped),
    ] {
        let r = run(dn, ni, fl, sess);
        assert_eq!(describe_run(&r, is_run_working(&r)).kind, kind);
    }
    let mut fin = run(1, 0, 1, Rs::Idle);
    (fin.progress.total, fin.steps) = (2, steps("work;report:work"));
    fin.statuses = vec![status(1, "work", "failed"), status(2, "report", "done")];
    assert_eq!(describe_run(&fin, false).kind, Rk::Done);

    let mut work = run(1, 0, 0, Rs::Running);
    work.steps = steps("a;b:a");
    work.statuses = vec![status(1, "a", "done"), status(2, "b", "started")];
    assert_eq!(run_control(&work, true, false, true), Some(Pc::Stop));
    assert_eq!(run_control(&work, false, false, true), Some(Pc::Play));
    assert_eq!(run_control(&work, true, false, false), None);
    let (mut first, mut second) = (run(0, 0, 0, Rs::Idle), run(0, 0, 0, Rs::Idle));
    (first.id, second.id) = ("first".into(), "second".into());
    work.descendant_runs = vec![first.clone()];
    first.title = "Renamed".into();
    let merged = merge_descendant_runs(&work, &[first, second.clone()]);
    assert!(
        merged.len() == 2 && merged[0].title == "Renamed" && !descendants_active(&work, &merged)
    );
    second.progress.needs_input = 1;
    assert!(
        descendants_active(&work, &[second])
            && run_glyph_state(Rk::Waiting) == StepState::NeedsInput
    );

    let msg = saved_workflow_message("$", WORKFLOW_ID, "Triage \"flaky\"", " Upload ", false);
    let parsed = parse_saved_workflow_run(&msg).unwrap();
    assert!(parsed.id == WORKFLOW_ID && parsed.details == "Upload");
    assert!(
        prompt_runs_workflow(&msg, WORKFLOW_ID) && !prompt_runs_workflow(&msg, &"b".repeat(32))
    );
    let mut fields = empty_trigger_fields(TriggerSource::Jira);
    (fields.scope, fields.instructions) = ("ES".into(), msg);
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
    assert!(prompt_runs_workflow(
        &encode_trigger_prompt(&cfg, &ctx),
        WORKFLOW_ID
    ));
}

#[test]
fn plan_proposals_and_description_edits() {
    let mut wf = WorkflowDetail::from_value(&fixture("workflow")).unwrap();
    let one = val(r#"[{"id":"explore","name":"Explore","depends_on":[]}]"#);
    let entry = prop_entry(3, 1_762_900_600, &one, "Rerun twice.");
    let prop = plan_proposal(&wf, &[entry], Sp::Unknown).unwrap();
    assert!(
        prop.has_changes
            && plan_save_description(&wf, &prop, true).unwrap().description == "Rerun twice."
    );
    assert!(
        plan_proposal(
            &wf,
            &[prop_entry(3, 1_762_900_100, &one, "Old.")],
            Sp::Unknown
        )
        .unwrap()
        .proposed_description
        .is_none()
    );
    let same = prop_entry(
        1,
        1_762_900_600,
        &steps_json(&wf.steps),
        &wf.workflow.description,
    );
    assert!(
        !plan_proposal(&wf, &[same], Sp::Unknown)
            .unwrap()
            .has_changes
    );

    wf.description_source = Some("plan-2".into());
    let plan = [prop_entry(5, 1, &one, "New words.")];
    assert_eq!(
        description_source_to_place(&wf, &plan).as_deref(),
        Some("plan-2")
    );
    for (pos, want) in [
        (Sp::At(4), Some("New words.")),
        (Sp::Unknown, None),
        (Sp::At(6), None),
    ] {
        assert_eq!(
            plan_proposal(&wf, &plan, pos)
                .unwrap()
                .proposed_description
                .as_deref(),
            want
        );
    }
    for (input, prop_desc, want) in [
        ("  ", None, De::Blank),
        (" Now ", None, De::KeepCurrent),
        ("Proposed", Some("Proposed"), De::UseProposed),
        (" Mine ", Some("Proposed"), De::Write("Mine".into())),
    ] {
        assert_eq!(description_edit(input, "Now", prop_desc), want);
    }
}
