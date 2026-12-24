//! The Tasks tab against `client-core/fixtures/journal/` and `sessionJournal.test.ts`.

use std::collections::BTreeSet;

use serde_json::{Value, json};

use super::messages::{
    continue_plan_message, is_stop_plan_message, stop_plan_message, task_action_message,
};
use super::tasks::{
    NativeTask, NativeTaskStatus, StepState, failed_upstream, is_plan_complete, paused_label,
    session_task_list, task_preview_text,
};
use super::view::{TaskAction, TaskDetail, TasksContext, list_names, tasks_view};
use super::*;

type Ns = NativeTaskStatus;
type Ss = StepState;
type Ta = TaskAction;

const WORKING: TasksContext = TasksContext {
    session_working: true,
    awaiting_user: false,
    can_send: true,
    journal_read: true,
    stopping: false,
};
const IDLE: TasksContext = TasksContext {
    session_working: false,
    ..WORKING
};

fn val(raw: &str) -> Value {
    serde_json::from_str(raw).unwrap()
}

fn fixture(name: &str) -> Value {
    let dir = env!("CARGO_MANIFEST_DIR");
    let full = format!("{dir}/../../fixtures/journal/{name}.json");
    val(&std::fs::read_to_string(&full).unwrap_or_else(|err| panic!("{full}: {err}")))
}

fn recorded() -> Vec<JournalEntry> {
    let page = JournalPage::from_value(&fixture("recorded-journal-newest")).unwrap();
    merge_journal_entries(&[&page.data])
}

fn status(id: &str, pos: i64, step: &str, state: &str) -> JournalEntry {
    let raw = json!({"id": id, "position": pos, "created_at": 100 + pos, "step": step, "author": {"type": "agent"}, "kind": "status", "content": {"status": state}});
    JournalEntry::from_value(&raw).unwrap()
}

fn plan(id: &str, pos: i64, steps: &str) -> JournalEntry {
    let content = json!({"version": 1, "name": "Plan", "steps": val(steps)});
    let raw = json!({"id": id, "position": pos, "created_at": 100 + pos, "step": null, "author": {"type": "agent"}, "kind": "plan", "content": content});
    JournalEntry::from_value(&raw).unwrap()
}

fn native(id: &str, content: &str, status: Ns, active: Option<&str>) -> NativeTask {
    let (id, content, active_form) = (id.into(), content.into(), active.map(str::to_owned));
    NativeTask {
        id,
        content,
        status,
        active_form,
    }
}

#[test]
fn decodes_merges_tracks_revisions_native_todos_and_messages() {
    let page = JournalPage::from_value(&fixture("recorded-journal-newest")).unwrap();
    assert!(!page.has_more && page.data.len() == 6);
    let entries = merge_journal_entries(&[&page.data]);
    let pos: Vec<_> = entries.iter().map(|item| item.position).collect();
    assert_eq!(pos, [0, 1, 2, 3, 4, 5]);
    let cur = current_plan(&entries).unwrap();
    assert_eq!(cur.plan_name(), Some("Ship the JSON flag"));
    assert_eq!(cur.steps[3].depends_on, ["test", "docs"]);
    let rev = GraphRevision::Text("9a3e1c0b7d6f4e2a8b5c1d0e3f2a4b6c".into());
    assert_eq!(plan_graph_revision(&entries), Some(rev));
    assert!(JournalEntry::from_value(&val(r#"{"id":"x"}"#)).is_err());
    let first = status("a", 2, "x", "started");
    let mut newer = first.clone();
    newer.text = Some("again".into());
    let merged = merge_journal_entries(&[&[first, status("b", 1, "x", "started")], &[newer]]);
    assert!(merged[0].id == "b" && merged[1].text.as_deref() == Some("again"));
    let mut start = plan("p1", 0, r#"[{"id":"a","name":"A","depends_on":[]}]"#);
    start.workflow_id = Some("wf_1".into());
    let p2 = plan("p2", 1, r#"[{"id":"a","name":"A2","depends_on":[]}]"#);
    let p3 = plan("p3", 1, r#"[{"id":"b","name":"B","depends_on":[]}]"#);
    let (renamed, rewired) = ([start.clone(), p2], [start, p3]);
    assert_eq!(
        plan_graph_revision(&renamed),
        Some(GraphRevision::Number(0))
    );
    assert_eq!(plan_workflow_id(&renamed).as_deref(), Some("wf_1"));
    assert_eq!(
        plan_graph_revision(&rewired),
        Some(GraphRevision::Number(1))
    );
    assert!(plan_workflow_id(&rewired).is_none());

    let todos = [
        native("task-1", "Read", Ns::Completed, None),
        native("task-2", "Fix", Ns::InProgress, Some("Fixing")),
        native("task-3", "Test", Ns::Pending, None),
    ];
    let markers: BTreeSet<String> = ["todo-task-1-done".into()].into();
    let view = tasks_view(&[], &todos, &markers, WORKING);
    assert!(view.native && view.rows[0].marker_id.as_deref() == Some("todo-task-1-done"));
    assert_eq!(view.preview.as_deref(), Some("Fixing"));
    assert_eq!(
        tasks_view(&[], &todos, &markers, IDLE).preview.as_deref(),
        Some("Stopped: Fix")
    );
    let mut unread = WORKING;
    unread.journal_read = false;
    assert!(tasks_view(&entries, &todos, &markers, unread).native);
    assert!(!tasks_view(&entries, &todos, &markers, WORKING).native);
    let steps = r#"[{"id":"a","name":"A","goal":"**Inputs:** change.\n\n- Fix\n- Ship","depends_on":[]},{"id":"b","name":"B","goal":"---","depends_on":["a"]}]"#;
    let preview = tasks_view(&[plan("p", 0, steps)], &[], &BTreeSet::new(), IDLE);
    let goal = Some("Inputs: change. Fix · Ship".into());
    assert_eq!(preview.rows[0].detail, Some(TaskDetail::Ready { goal }));
    assert!(preview.rows[1].detail.is_none());
    for (act, pfx) in [
        (Ta::Run, "Run the task"),
        (Ta::Retry, "Retry the task"),
        (Ta::Proceed, "It's fine to continue the task"),
    ] {
        let msg = task_action_message(act, "Build").unwrap();
        assert!(msg.starts_with(&format!("{pfx} \"Build\"")));
    }
    assert!(task_action_message(Ta::Stop, "Build").is_none());
    assert!(continue_plan_message(Some("Ship")).starts_with("Continue the plan \"Ship\""));
    let padded = format!("  {}\n", stop_plan_message(Some("Ship \"it\"")));
    assert!(is_stop_plan_message(&stop_plan_message(None)));
    assert!(is_stop_plan_message(&padded) && !is_stop_plan_message(&continue_plan_message(None)));
}

#[test]
fn recorded_plan_transitions_across_working_idle_waiting_and_stopping() {
    let empty = BTreeSet::new();
    let entries = recorded();
    let vw = |list: &[JournalEntry], ctx| tasks_view(list, &[], &empty, ctx);
    let view = vw(&entries, WORKING);
    assert!(view.from_plan && !view.native && view.can_stop && !view.can_continue);
    assert!(view.summary == "2 of 4 finished" && view.preview.as_deref() == Some("Run the tests"));
    let states: Vec<_> = view.rows.iter().map(|row| row.state).collect();
    assert_eq!(states, [Ss::Done, Ss::Running, Ss::Failed, Ss::Waiting]);
    assert!(view.rows[1].counts_up && view.rows[1].action == Some(Ta::Stop));
    assert_eq!(view.rows[2].action, Some(Ta::Retry));
    let failed = "Update the docs".into();
    assert_eq!(view.rows[3].detail, Some(TaskDetail::CantStart { failed }));
    let idle = vw(&entries, IDLE);
    assert!(idle.rows[1].state == Ss::Stopped && idle.rows[1].action == Some(Ta::Continue));
    assert!(idle.paused.as_deref() == Some("Stopped") && idle.can_continue && !idle.can_stop);
    let mut ended = entries.clone();
    ended.last_mut().unwrap().scheduled_task_run_id = Some("run_1".into());
    assert_eq!(vw(&ended, IDLE).paused.as_deref(), Some("Run ended"));
    let mut wait_ctx = WORKING;
    wait_ctx.awaiting_user = true;
    let waiting = vw(&entries, wait_ctx);
    assert!(waiting.rows[1].state == Ss::NeedsInput && waiting.rows[1].action == Some(Ta::Proceed));
    let mut stop_ctx = WORKING;
    stop_ctx.stopping = true;
    let stopping = vw(&entries, stop_ctx);
    assert!(stopping.stopping && !stopping.can_stop);
    assert!(stopping.rows.iter().all(|row| row.action != Some(Ta::Stop)));
    let mut read_ctx = IDLE;
    (read_ctx.can_send, read_ctx.stopping) = (false, true);
    let reader = vw(&entries, read_ctx);
    assert!(!reader.stopping && !reader.can_continue);
    assert!(reader.rows.iter().all(|row| row.action.is_none()));
}

#[test]
fn restart_run_boundary_completion_and_upstream_failures() {
    let empty = BTreeSet::new();
    let prog = |items: &[JournalEntry]| session_task_list(items, &[], false, false).progress;
    let three = r#"[{"id":"a","name":"A","depends_on":[]},{"id":"b","name":"B","depends_on":["a"]},{"id":"c","name":"C","depends_on":["b"]}]"#;
    let mut entries = vec![plan("p", 0, three)];
    for (pos, state) in [(1, "started"), (2, "failed"), (3, "started"), (4, "done")] {
        entries.push(status(&format!("s{pos}"), pos, "a", state));
    }
    let view = tasks_view(&entries, &[], &empty, IDLE);
    let hist = &view.rows[0].history;
    let restarted: Vec<_> = hist.iter().map(|item| item.restarted).collect();
    assert_eq!(restarted, [false, false, true, false]);
    assert!(view.rows[0].started_at == Some(103) && view.rows[1].state == Ss::Ready);
    assert_eq!(view.rows[1].action, Some(Ta::Run));
    let boundary = r#"{"id":"r","position":5,"created_at":200,"kind":"plan_status","author":{"type":"omnigent"},"content":{"status":"started"}}"#;
    entries.push(JournalEntry::from_value(&val(boundary)).unwrap());
    assert_eq!(
        tasks_view(&entries, &[], &empty, IDLE).rows[0].state,
        Ss::Ready
    );
    let two = r#"[{"id":"a","name":"A","depends_on":[]},{"id":"b","name":"B","depends_on":["a"]}]"#;
    let done = [
        plan("p", 0, two),
        status("s1", 1, "a", "done"),
        status("s2", 2, "b", "done"),
    ];
    let rev0 = GraphRevision::Number(0);
    let done_prog = prog(&done);
    assert!(is_plan_complete(&done_prog, Some(&rev0)));
    assert!(paused_label(&done_prog, &done, false).is_none());
    assert!(!tasks_view(&done, &[], &empty, WORKING).can_stop);
    let mut reopened = Vec::from(done);
    reopened.push(status("s3", 3, "a", "started"));
    assert!(!is_plan_complete(&prog(&reopened), Some(&rev0)));
    let added = [plan("p", 0, two), status("s2", 1, "b", "done")];
    let rev5 = GraphRevision::Number(5);
    assert!(!is_plan_complete(&prog(&added), Some(&rev5)));
    let failed = [plan("p", 0, three), status("s1", 1, "a", "failed")];
    let fail_prog = prog(&failed);
    assert_eq!(
        task_preview_text(&fail_prog, None, None).as_deref(),
        Some("Failed: A")
    );
    assert_eq!(failed_upstream(&fail_prog)["c"], ["a"]);
    assert_eq!(
        list_names(&["A".into(), "B".into(), "C".into()]),
        "A, B and C"
    );
}
