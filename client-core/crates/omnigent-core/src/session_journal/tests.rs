//! The Tasks tab against `client-core/fixtures/journal/` and `sessionJournal.test.ts`.

use std::collections::BTreeSet;

use serde_json::{Value, json};

use super::tasks::{
    NativeTask, NativeTaskStatus, StepState, failed_upstream, is_plan_complete, session_task_list,
    task_preview_text,
};
use super::view::{TaskAction, TaskDetail, TasksContext, tasks_view};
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
    val(&std::fs::read_to_string(&full).unwrap_or_else(|e| panic!("{full}: {e}")))
}
fn recorded() -> Vec<JournalEntry> {
    let page = JournalPage::from_value(&fixture("recorded-journal-newest")).unwrap();
    merge_journal_entries(&[&page.data])
}
fn status(id: &str, pos: i64, step: &str, state: &str) -> JournalEntry {
    let raw = json!({"id": id, "position": pos, "created_at": 100 + pos, "step": step,
        "author": {"type": "agent"}, "kind": "status", "content": {"status": state}});
    JournalEntry::from_value(&raw).unwrap()
}
fn plan(id: &str, pos: i64, steps: &str) -> JournalEntry {
    let content = json!({"version": 1, "name": "Plan", "steps": val(steps)});
    let raw = json!({"id": id, "position": pos, "created_at": 100 + pos, "step": null,
        "author": {"type": "agent"}, "kind": "plan", "content": content});
    JournalEntry::from_value(&raw).unwrap()
}

#[test]
fn decodes_recorded_journal_revisions_and_native_todos() {
    let entries = recorded();
    assert_eq!(entries.len(), 6);
    let cur = current_plan(&entries).unwrap();
    assert_eq!(cur.plan_name(), Some("Ship the JSON flag"));
    assert_eq!(cur.steps[3].depends_on, ["test", "docs"]);
    let rev = GraphRevision::Text("9a3e1c0b7d6f4e2a8b5c1d0e3f2a4b6c".into());
    assert_eq!(plan_graph_revision(&entries), Some(rev));
    assert!(JournalEntry::from_value(&val(r#"{"id":"x"}"#)).is_err());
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
    let mk = |id: &str, c: &str, s, a: Option<&str>| NativeTask {
        id: id.into(),
        content: c.into(),
        status: s,
        active_form: a.map(str::to_owned),
    };
    let todos = [
        mk("task-1", "Read", Ns::Completed, None),
        mk("task-2", "Fix", Ns::InProgress, Some("Fixing")),
    ];
    let markers: BTreeSet<String> = ["todo-task-1-done".into()].into();
    let view = tasks_view(&[], &todos, &markers, WORKING);
    assert!(view.native && view.rows[0].marker_id.as_deref() == Some("todo-task-1-done"));
    assert_eq!(view.preview.as_deref(), Some("Fixing"));
    assert!(!tasks_view(&entries, &todos, &markers, WORKING).native);
}

#[test]
fn recorded_plan_transitions_and_run_boundaries() {
    let empty = BTreeSet::new();
    let entries = recorded();
    let vw = |list: &[JournalEntry], ctx| tasks_view(list, &[], &empty, ctx);
    let view = vw(&entries, WORKING);
    assert!(view.from_plan && view.can_stop && !view.can_continue);
    assert_eq!(view.summary, "2 of 4 finished");
    let states: Vec<_> = view.rows.iter().map(|r| r.state).collect();
    assert_eq!(states, [Ss::Done, Ss::Running, Ss::Failed, Ss::Waiting]);
    assert!(view.rows[1].action == Some(Ta::Stop) && view.rows[2].action == Some(Ta::Retry));
    let failed = "Update the docs".into();
    assert_eq!(view.rows[3].detail, Some(TaskDetail::CantStart { failed }));
    let idle = vw(&entries, IDLE);
    assert!(idle.rows[1].state == Ss::Stopped && idle.can_continue && !idle.can_stop);
    let wait = vw(
        &entries,
        TasksContext {
            awaiting_user: true,
            ..WORKING
        },
    );
    assert!(wait.rows[1].state == Ss::NeedsInput && wait.rows[1].action == Some(Ta::Proceed));
    let stop = vw(
        &entries,
        TasksContext {
            stopping: true,
            ..WORKING
        },
    );
    assert!(stop.stopping && !stop.can_stop);
    let read = vw(
        &entries,
        TasksContext {
            can_send: false,
            ..IDLE
        },
    );
    assert!(read.rows.iter().all(|r| r.action.is_none()));

    let three = r#"[{"id":"a","name":"A","depends_on":[]},{"id":"b","name":"B","depends_on":["a"]},{"id":"c","name":"C","depends_on":["b"]}]"#;
    let mut seq = vec![plan("p", 0, three)];
    for (pos, st) in [(1, "started"), (2, "failed"), (3, "started"), (4, "done")] {
        seq.push(status(&format!("s{pos}"), pos, "a", st));
    }
    let v = vw(&seq, IDLE);
    let restarted: Vec<_> = v.rows[0].history.iter().map(|i| i.restarted).collect();
    assert_eq!(restarted, [false, false, true, false]);
    assert!(v.rows[1].state == Ss::Ready && v.rows[1].action == Some(Ta::Run));
    let bnd = r#"{"id":"r","position":5,"created_at":200,"kind":"plan_status","author":{"type":"omnigent"},"content":{"status":"started"}}"#;
    seq.push(JournalEntry::from_value(&val(bnd)).unwrap());
    assert_eq!(vw(&seq, IDLE).rows[0].state, Ss::Ready);
    let prog = |items: &[JournalEntry]| session_task_list(items, &[], false, false).progress;
    let two = r#"[{"id":"a","name":"A","depends_on":[]},{"id":"b","name":"B","depends_on":["a"]}]"#;
    let done = [
        plan("p", 0, two),
        status("s1", 1, "a", "done"),
        status("s2", 2, "b", "done"),
    ];
    let rev0 = GraphRevision::Number(0);
    assert!(is_plan_complete(&prog(&done), Some(&rev0)));
    let fail = prog(&[plan("p", 0, three), status("s1", 1, "a", "failed")]);
    assert_eq!(
        task_preview_text(&fail, None, None).as_deref(),
        Some("Failed: A")
    );
    assert_eq!(failed_upstream(&fail)["c"], ["a"]);
}
