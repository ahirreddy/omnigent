//! The Tasks tab against `client-core/fixtures/journal/` and `sessionJournal.test.ts`.

use super::tasks::{
    NativeTask, NativeTaskStatus as Ns, StepState as Ss, failed_upstream, is_plan_complete,
    session_task_list, task_preview_text,
};
use super::view::{TaskAction as Ta, TaskDetail, TasksContext, tasks_view};
use super::*;
use crate::testing::{asserts, eqs};
use serde_json::{Value, json};
use std::collections::BTreeSet;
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
fn recorded() -> Vec<JournalEntry> {
    let full = format!(
        "{}/../../fixtures/journal/recorded-journal-newest.json",
        env!("CARGO_MANIFEST_DIR")
    );
    let page = JournalPage::from_value(&val(
        &std::fs::read_to_string(&full).unwrap_or_else(|e| panic!("{full}: {e}"))
    ))
    .unwrap();
    merge_journal_entries(&[&page.data])
}
fn status(id: &str, pos: i64, step: &str, state: &str) -> JournalEntry {
    JournalEntry::from_value(&json!({"id": id, "position": pos, "created_at": 100 + pos, "step": step, "author": {"type": "agent"}, "kind": "status", "content": {"status": state}})).unwrap()
}
fn plan(id: &str, pos: i64, steps: &str) -> JournalEntry {
    JournalEntry::from_value(&json!({"id": id, "position": pos, "created_at": 100 + pos, "step": null, "author": {"type": "agent"}, "kind": "plan", "content": {"version": 1, "name": "Plan", "steps": val(steps)}})).unwrap()
}

#[test]
fn decodes_recorded_journal_revisions_and_native_todos() {
    let entries = recorded();
    let cur = current_plan(&entries).unwrap();
    let mut start = plan("p1", 0, r#"[{"id":"a","name":"A","depends_on":[]}]"#);
    start.workflow_id = Some("wf_1".into());
    let (renamed, rewired) = (
        [
            start.clone(),
            plan("p2", 1, r#"[{"id":"a","name":"A2","depends_on":[]}]"#),
        ],
        [
            start,
            plan("p3", 1, r#"[{"id":"b","name":"B","depends_on":[]}]"#),
        ],
    );
    let mk = |id: &str, c: &str, status, a: Option<&str>| NativeTask {
        id: id.into(),
        content: c.into(),
        status,
        active_form: a.map(str::to_owned),
    };
    let todos = [
        mk("task-1", "Read", Ns::Completed, None),
        mk("task-2", "Fix", Ns::InProgress, Some("Fixing")),
    ];
    let markers: BTreeSet<String> = ["todo-task-1-done".into()].into();
    let view = tasks_view(&[], &todos, &markers, WORKING);
    eqs! {
        (entries.len(), cur.plan_name(), cur.steps[3].depends_on.as_slice()) => (6, Some("Ship the JSON flag"), &["test".to_owned(), "docs".to_owned()][..]);
        plan_graph_revision(&entries) => Some(GraphRevision::Text("9a3e1c0b7d6f4e2a8b5c1d0e3f2a4b6c".into()));
        (plan_graph_revision(&renamed), plan_workflow_id(&renamed).as_deref()) => (Some(GraphRevision::Number(0)), Some("wf_1"));
        (plan_graph_revision(&rewired), plan_workflow_id(&rewired)) => (Some(GraphRevision::Number(1)), None);
        (view.native, view.rows[0].marker_id.as_deref(), view.preview.as_deref()) => (true, Some("todo-task-1-done"), Some("Fixing"));
    }
    asserts! { JournalEntry::from_value(&val(r#"{"id":"x"}"#)).is_err(); !tasks_view(&entries, &todos, &markers, WORKING).native; }
}

#[test]
fn recorded_plan_transitions_and_run_boundaries() {
    let (empty, entries) = (BTreeSet::new(), recorded());
    let vw = |list: &[JournalEntry], ctx| tasks_view(list, &[], &empty, ctx);
    let (view, idle) = (vw(&entries, WORKING), vw(&entries, IDLE));
    let wait = vw(
        &entries,
        TasksContext {
            awaiting_user: true,
            ..WORKING
        },
    );
    let stop = vw(
        &entries,
        TasksContext {
            stopping: true,
            ..WORKING
        },
    );
    let read = vw(
        &entries,
        TasksContext {
            can_send: false,
            ..IDLE
        },
    );
    let three = r#"[{"id":"a","name":"A","depends_on":[]},{"id":"b","name":"B","depends_on":["a"]},{"id":"c","name":"C","depends_on":["b"]}]"#;
    let mut seq = vec![plan("p", 0, three)];
    for (pos, st) in [(1, "started"), (2, "failed"), (3, "started"), (4, "done")] {
        seq.push(status(&format!("s{pos}"), pos, "a", st));
    }
    let v = vw(&seq, IDLE);
    seq.push(JournalEntry::from_value(&val(r#"{"id":"r","position":5,"created_at":200,"kind":"plan_status","author":{"type":"omnigent"},"content":{"status":"started"}}"#)).unwrap());
    let prog = |items: &[JournalEntry]| session_task_list(items, &[], false, false).progress;
    let two = r#"[{"id":"a","name":"A","depends_on":[]},{"id":"b","name":"B","depends_on":["a"]}]"#;
    let done = [
        plan("p", 0, two),
        status("s1", 1, "a", "done"),
        status("s2", 2, "b", "done"),
    ];
    let fail = prog(&[plan("p", 0, three), status("s1", 1, "a", "failed")]);
    eqs! {
        view.summary => "2 of 4 finished";
        view.rows.iter().map(|r| r.state).collect::<Vec<_>>() => [Ss::Done, Ss::Running, Ss::Failed, Ss::Waiting];
        view.rows[3].detail => Some(TaskDetail::CantStart { failed: "Update the docs".into() });
        v.rows[0].history.iter().map(|i| i.restarted).collect::<Vec<_>>() => [false, false, true, false];
        vw(&seq, IDLE).rows[0].state => Ss::Ready;
        task_preview_text(&fail, None, None).as_deref() => Some("Failed: A");
        failed_upstream(&fail)["c"] => ["a"];
    }
    asserts! {
        view.from_plan; view.can_stop; !view.can_continue; view.rows[1].action == Some(Ta::Stop); view.rows[2].action == Some(Ta::Retry);
        idle.rows[1].state == Ss::Stopped; idle.can_continue; !idle.can_stop;
        wait.rows[1].state == Ss::NeedsInput; wait.rows[1].action == Some(Ta::Proceed);
        stop.stopping; !stop.can_stop; read.rows.iter().all(|r| r.action.is_none());
        v.rows[1].state == Ss::Ready; v.rows[1].action == Some(Ta::Run); is_plan_complete(&prog(&done), Some(&GraphRevision::Number(0)));
    }
}
