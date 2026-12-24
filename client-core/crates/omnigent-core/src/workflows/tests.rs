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
    let dir = env!("CARGO_MANIFEST_DIR");
    let full = format!("{dir}/../../fixtures/workflows/{name}.json");
    val(&std::fs::read_to_string(&full).unwrap_or_else(|err| panic!("{full}: {err}")))
}

fn steps(spec: &str) -> Vec<PlanStep> {
    let mut out = Vec::new();
    for part in spec.split(';') {
        let (id, deps) = part.split_once(':').unwrap_or((part, ""));
        let depends_on: Vec<_> = deps
            .split(',')
            .filter(|dep| !dep.is_empty())
            .map(str::to_owned)
            .collect();
        out.push(PlanStep {
            id: id.into(),
            name: id.into(),
            goal: None,
            depends_on,
        });
    }
    out
}

fn status(pos: i64, step: &str, state: &str) -> JournalEntry {
    let raw = json!({"id": format!("s{pos}"), "position": pos, "created_at": 100 + pos, "step": step, "kind": "status", "content": {"status": state, "graph_revision": "graph-0"}});
    JournalEntry::from_value(&raw).unwrap()
}

fn run(done: u32, needs_input: u32, failed: u32, session_status: Rs) -> WorkflowRun {
    let raw = r#"{"id":"cccccccccccccccccccccccccccccccc","session_id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","workflow_id":"0123456789abcdef0123456789abcdef","plan_graph_revision":"graph-0","title":"Fix upload","started_at":1762900000,"is_current":true,"workflow_name":"Triage"}"#;
    let mut item = WorkflowRun::from_value(&val(raw)).unwrap();
    (item.progress.total, item.progress.done) = (5, done);
    (item.progress.needs_input, item.progress.failed) = (needs_input, failed);
    item.session_status = session_status;
    item
}

fn label(item: &WorkflowRun) -> (Rk, String) {
    let state = describe_run(item, is_run_working(item));
    (state.kind, state.label)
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
    let ids: Vec<&str> = detail.steps.iter().map(|item| item.id.as_str()).collect();
    assert_eq!(ids, ["explore", "rerun", "file"]);
    let draft = json!({"id": WORKFLOW_ID, "name": "N", "description": "", "steps": []});
    assert!(
        WorkflowDetail::from_value(&draft)
            .unwrap()
            .workflow
            .is_draft
    );
    let raw = json!({"id": WORKFLOW_ID, "name": "T", "description": "", "viewer_role": "viewer", "owner_display_name": "Ada"});
    let mut shared = SavedWorkflow::from_value(&raw).unwrap();
    assert_eq!(shared.shared_by().as_deref(), Some("Ada"));
    shared.owner_display_name = None;
    assert_eq!(shared.shared_by().as_deref(), Some("someone else"));
    let row = json!({"id": WORKFLOW_ID, "name": "A", "description": "a"});
    for (more, next, want) in [
        (true, Some("next"), Some("next")),
        (true, None, Some("last")),
        (false, Some("next"), None),
    ] {
        let mut page = json!({"data": [&row], "has_more": more, "last_id": "last"});
        if let Some(cur) = next {
            page["next_cursor"] = json!(cur);
        }
        let dec = WorkflowPage::from_owned_value(&page).unwrap();
        assert_eq!(dec.next_cursor.as_deref(), want);
    }
    let shared_page = WorkflowPage::from_shared_value(&json!({"data": [row]})).unwrap();
    assert!(shared_page.workflows[0].shared_with_me);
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
    assert!(!runs.runs[1].is_current && runs.runs[1].archived);

    let layout = layout_steps(&steps("explore;fix:explore;docs:explore;pr:fix,docs"));
    assert_eq!((layout.rows, layout.columns), (3, 2));
    let nodes = &layout.nodes;
    for spec in "explore=1:0:1 fix=2:1:0 docs=3:1:2 pr=4:2:1".split(' ') {
        let (id, pos) = spec.split_once('=').unwrap();
        let node = nodes.iter().find(|item| item.id == id).unwrap();
        let got = format!("{}:{}:{}", node.number, node.row, node.half_column);
        assert_eq!(got, pos);
    }
    assert_eq!(layout_steps(&steps("a:ghost;b:a")).edges.len(), 1);
    assert_eq!(layout_steps(&steps("a:b;b:a")).edges.len(), 2);
    let spec = "explore;reproduce:explore;fix:explore,reproduce,reproduce;history:explore,reproduce;pr:explore,reproduce,fix,history";
    let red = steps(spec);
    let rev: Vec<_> = red.iter().rev().cloned().collect();
    let expected = "explore->reproduce,fix->pr,history->pr,reproduce->fix,reproduce->history";
    let want: Vec<_> = expected.split(',').collect();
    for ordered in [red.as_slice(), rev.as_slice()] {
        let mut got = Vec::new();
        for edge in layout_steps(ordered).edges {
            got.push(format!("{}->{}", edge.from, edge.to));
        }
        got.sort_unstable();
        assert_eq!(got, want);
    }
    let want_json = val(r#"[{"id":"b","name":"b","goal":null,"depends_on":["a"]}]"#);
    assert_eq!(steps_json(&steps("b:a")), want_json);
}

#[test]
fn run_states_working_signals_controls_and_descendants() {
    for (dn, ni, fl, sess, kind, text) in [
        (2, 1, 0, Rs::Running, Rk::Waiting, "Waiting for you"),
        (5, 0, 0, Rs::Idle, Rk::Done, "Done"),
        (2, 0, 1, Rs::Running, Rk::Running, "2 of 5 done"),
        (2, 0, 1, Rs::Idle, Rk::Failed, "Failed \u{b7} 2 of 5 done"),
        (3, 0, 0, Rs::Idle, Rk::Stopped, "3 of 5 done"),
        (
            1,
            0,
            0,
            Rs::Failed,
            Rk::Failed,
            "Session failed \u{b7} 1 of 5 done",
        ),
    ] {
        assert_eq!(label(&run(dn, ni, fl, sess)), (kind, text.into()));
    }
    let mut fin = run(1, 0, 1, Rs::Idle);
    (fin.progress.total, fin.steps) = (2, steps("work;report:work"));
    fin.statuses = vec![status(1, "work", "failed"), status(2, "report", "done")];
    assert_eq!(label(&fin), (Rk::Done, "Finished, 1 failed".into()));
    fin.plan_graph_revision = Some(GraphRevision::Number(3));
    assert_eq!(label(&fin).0, Rk::Failed);
    let mut active = run(0, 0, 0, Rs::Idle);
    active.background_work_running = true;
    assert!(is_run_working(&active) && label(&active).0 == Rk::Running);
    (active.background_work_running, active.sandbox_launching) = (false, true);
    assert!(is_run_launching(&active) && is_run_working(&active));
    active.is_current = false;
    assert!(!is_run_working(&active) && describe_run(&active, true).kind == Rk::Stopped);

    let mut work = run(1, 0, 0, Rs::Running);
    work.steps = steps("a;b:a");
    work.statuses = vec![status(1, "a", "done"), status(2, "b", "started")];
    for (working, is_stopping, send, want) in [
        (true, false, true, Some(Pc::Stop)),
        (true, true, true, Some(Pc::Stopping)),
        (false, false, true, Some(Pc::Play)),
        (true, false, false, None),
    ] {
        assert_eq!(run_control(&work, working, is_stopping, send), want);
    }
    let mut archived = work.clone();
    archived.archived = true;
    assert_eq!(run_control(&archived, true, false, true), None);
    work.statuses.push(status(3, "b", "done"));
    assert_eq!(run_control(&work, false, false, true), None);
    let mut nested = run(0, 0, 0, Rs::Idle);
    let pid = "p".repeat(32);
    nested.started_by = Some(RunStarter {
        session_id: pid.clone(),
        title: "Parent".into(),
    });
    assert!(run_starter_shown(&nested, Some(&pid)).is_none());
    assert!(run_starter_shown(&nested, Some("other")).is_some());
    let (mut first, mut second) = (run(0, 0, 0, Rs::Idle), run(0, 0, 0, Rs::Idle));
    (first.id, second.id) = ("first".into(), "second".into());
    nested.descendant_runs = vec![first.clone()];
    first.title = "Renamed".into();
    let merged = merge_descendant_runs(&nested, &[first, second.clone()]);
    assert!(merged.len() == 2 && merged[0].title == "Renamed");
    assert!(!descendants_active(&nested, &merged));
    second.progress.needs_input = 1;
    assert!(descendants_active(&nested, &[second]));
    assert_eq!(run_glyph_state(Rk::Waiting), StepState::NeedsInput);
}

#[test]
fn search_cloning_messages_and_trigger_workflow_matching() {
    let row_a = json!({"id": WORKFLOW_ID, "name": "Triage flaky", "description": "Rerun suite", "is_draft": false});
    let row_b =
        json!({"id": WORKFLOW_ID, "name": "Notes", "description": "Draft PRs", "is_draft": true});
    let all = [
        SavedWorkflow::from_value(&row_a).unwrap(),
        SavedWorkflow::from_value(&row_b).unwrap(),
    ];
    assert_eq!(matching_workflows(&all, "RERUN").len(), 1);
    assert_eq!(runnable_workflows(&all, "").len(), 1);
    assert_eq!(
        runnable_workflows(&all, "suite"),
        Vec::<SavedWorkflow>::new()
    );
    assert!(workflow_name_taken(&["Triage".into()], " Triage "));
    assert_eq!(clone_name("Triage", 1), "Triage (copy)");
    assert_eq!(clone_name(&"x".repeat(80), 12).chars().count(), 80);
    let msg = saved_workflow_message("$", WORKFLOW_ID, "Triage \"flaky\"", " Upload ", false);
    let parsed = parse_saved_workflow_run(&msg).unwrap();
    assert!(parsed.id == WORKFLOW_ID && parsed.name == "Triage \"flaky\"");
    assert_eq!(parsed.details, "Upload");
    assert!(parse_saved_workflow_run("/workflow Add retries").is_none());
    let prompt = run_saved_workflow_prompt(WORKFLOW_ID, "Triage", "PROJ-12", true);
    assert!(prompt.ends_with(REVIEW_PLAN_FIRST));
    assert!(workflow_message("/", "Flag", true).contains(REVIEW_PLAN_FIRST));
    assert!(save_workflow_message("$", "Triage").starts_with("$save-workflow "));
    let mut detail = WorkflowDetail::from_value(&fixture("workflow")).unwrap();
    assert!(edit_workflow_plan_prompt(&detail).contains("sys_workflow_load"));
    detail.steps.clear();
    assert!(edit_workflow_plan_prompt(&detail).starts_with("Help me design"));
    assert!(prompt_runs_workflow(&msg, WORKFLOW_ID));
    assert!(!prompt_runs_workflow(&msg, &"b".repeat(32)));
    let mut fields = empty_trigger_fields(TriggerSource::Jira);
    (fields.scope, fields.instructions) = ("ES".into(), msg);
    let worker = TriggerWorker {
        placement: WorkerPlacement::SameHost,
        agent_id: None,
        model: String::new(),
        effort: String::new(),
        permission_mode: String::new(),
    };
    let config = TriggerConfig {
        source: TriggerSource::Jira,
        fields,
        task_session: false,
        worker,
    };
    let ctx = TriggerConfigContext {
        session_link: "https://example.com/c/s".into(),
        polling_interval_minutes: None,
        task_session_title: None,
        message_max_chars: None,
        workflow_ids: false,
    };
    let encoded = encode_trigger_prompt(&config, &ctx);
    assert!(prompt_runs_workflow(&encoded, WORKFLOW_ID));
}

#[test]
fn plan_proposals_track_description_source_and_edits() {
    let mut wf = WorkflowDetail::from_value(&fixture("workflow")).unwrap();
    let one = val(r#"[{"id":"explore","name":"Explore","depends_on":[]}]"#);
    let entry = prop_entry(3, 1_762_900_600, &one, "Rerun twice.");
    let prop = plan_proposal(&wf, &[entry], Sp::Unknown).unwrap();
    let keep = plan_save_description(&wf, &prop, false).unwrap();
    let take = plan_save_description(&wf, &prop, true).unwrap();
    assert!(prop.has_changes && keep.description == wf.workflow.description);
    assert_eq!(take.description, "Rerun twice.");
    let old = prop_entry(3, 1_762_900_100, &one, "Old.");
    let stale = plan_proposal(&wf, &[old], Sp::Unknown).unwrap();
    assert!(stale.has_changes && stale.proposed_description.is_none());
    let cur_steps = steps_json(&wf.steps);
    let same = prop_entry(1, 1_762_900_600, &cur_steps, &wf.workflow.description);
    let empty = prop_entry(2, 1_762_900_700, &json!([]), "X");
    for item in [same, empty] {
        assert!(
            !plan_proposal(&wf, &[item], Sp::Unknown)
                .unwrap()
                .has_changes
        );
    }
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
        (Sp::Elsewhere, None),
    ] {
        let got = plan_proposal(&wf, &plan, pos).unwrap().proposed_description;
        assert_eq!(got.as_deref(), want);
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
