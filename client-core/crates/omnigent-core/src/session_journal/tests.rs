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

fn fixture(name: &str) -> Value {
    let full = format!(
        "{}/../../fixtures/journal/{name}.json",
        env!("CARGO_MANIFEST_DIR")
    );
    let text = std::fs::read_to_string(&full).unwrap_or_else(|error| panic!("{full}: {error}"));
    serde_json::from_str(&text).unwrap()
}

fn recorded() -> Vec<JournalEntry> {
    let page = JournalPage::from_value(&fixture("recorded-journal-newest")).unwrap();
    merge_journal_entries(&[&page.data])
}

#[allow(
    clippy::needless_pass_by_value,
    reason = "takes JSON literals from tests"
)]
fn entry(value: Value) -> JournalEntry {
    JournalEntry::from_value(&value).unwrap()
}

fn status(id: &str, position: i64, step: &str, status: &str) -> JournalEntry {
    entry(json!({
        "id": id, "position": position, "created_at": 100 + position, "step": step,
        "author": {"type": "agent"}, "kind": "status", "content": {"status": status},
    }))
}

#[allow(
    clippy::needless_pass_by_value,
    reason = "takes JSON literals from tests"
)]
fn plan(id: &str, position: i64, steps: Value) -> JournalEntry {
    entry(json!({
        "id": id, "position": position, "created_at": 100 + position, "step": null,
        "author": {"type": "agent"}, "kind": "plan",
        "content": {"version": 1, "name": "Plan", "steps": steps},
    }))
}

fn native(id: &str, content: &str, status: NativeTaskStatus, active: Option<&str>) -> NativeTask {
    NativeTask {
        id: id.into(),
        content: content.into(),
        status,
        active_form: active.map(str::to_owned),
    }
}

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

#[test]
fn decodes_merges_and_tracks_plan_revision_and_workflow_id() {
    let page = JournalPage::from_value(&fixture("recorded-journal-newest")).unwrap();
    assert!(!page.has_more && page.data.len() == 6);
    let entries = merge_journal_entries(&[&page.data]);
    assert_eq!(
        entries.iter().map(|e| e.position).collect::<Vec<_>>(),
        [0, 1, 2, 3, 4, 5]
    );
    let current = current_plan(&entries).unwrap();
    assert_eq!(current.plan_name(), Some("Ship the JSON flag"));
    assert_eq!(current.steps[3].depends_on, ["test", "docs"]);
    assert_eq!(
        plan_graph_revision(&entries),
        Some(GraphRevision::Text(
            "9a3e1c0b7d6f4e2a8b5c1d0e3f2a4b6c".into()
        ))
    );
    assert!(JournalEntry::from_value(&json!({"id": "x"})).is_err());

    let first = status("a", 2, "x", "started");
    let mut newer = first.clone();
    newer.text = Some("again".into());
    let merged = merge_journal_entries(&[
        &[first, status("b", 1, "x", "started")],
        std::slice::from_ref(&newer),
    ]);
    assert_eq!(
        (merged[0].id.as_str(), merged[1].text.as_deref()),
        ("b", Some("again"))
    );

    let steps = json!([{"id": "a", "name": "A", "depends_on": []}]);
    let mut start = plan("p1", 0, steps);
    start.workflow_id = Some("wf_1".into());
    let rename = plan(
        "p2",
        1,
        json!([{"id": "a", "name": "A2", "depends_on": []}]),
    );
    let rewire = plan("p3", 1, json!([{"id": "b", "name": "B", "depends_on": []}]));
    assert_eq!(
        plan_graph_revision(&[start.clone(), rename.clone()]),
        Some(GraphRevision::Number(0))
    );
    assert_eq!(
        plan_workflow_id(&[start.clone(), rename]).as_deref(),
        Some("wf_1")
    );
    assert_eq!(
        plan_graph_revision(&[start.clone(), rewire.clone()]),
        Some(GraphRevision::Number(1))
    );
    assert_eq!(plan_workflow_id(&[start, rewire]), None);
}

#[test]
fn recorded_plan_transitions_across_working_idle_waiting_and_stopping() {
    let view = tasks_view(&recorded(), &[], &BTreeSet::new(), WORKING);
    assert!(view.from_plan && !view.native && view.can_stop && !view.can_continue);
    assert_eq!(
        (view.summary.as_str(), view.preview.as_deref()),
        ("2 of 4 finished", Some("Run the tests"))
    );
    assert_eq!(
        view.rows.iter().map(|r| r.state).collect::<Vec<_>>(),
        [
            StepState::Done,
            StepState::Running,
            StepState::Failed,
            StepState::Waiting
        ]
    );
    assert!(view.rows[1].counts_up && view.rows[1].action == Some(TaskAction::Stop));
    assert_eq!(view.rows[2].action, Some(TaskAction::Retry));
    assert_eq!(
        view.rows[3].detail,
        Some(TaskDetail::CantStart {
            failed: "Update the docs".into()
        })
    );

    let idle = tasks_view(&recorded(), &[], &BTreeSet::new(), IDLE);
    assert_eq!(
        (idle.rows[1].state, idle.rows[1].action),
        (StepState::Stopped, Some(TaskAction::Continue))
    );
    assert!(idle.paused.as_deref() == Some("Stopped") && idle.can_continue && !idle.can_stop);
    let mut run_ended = recorded();
    run_ended.last_mut().unwrap().scheduled_task_run_id = Some("run_1".into());
    assert_eq!(
        tasks_view(&run_ended, &[], &BTreeSet::new(), IDLE)
            .paused
            .as_deref(),
        Some("Run ended")
    );

    let waiting = tasks_view(
        &recorded(),
        &[],
        &BTreeSet::new(),
        TasksContext {
            awaiting_user: true,
            ..WORKING
        },
    );
    assert_eq!(
        (waiting.rows[1].state, waiting.rows[1].action),
        (StepState::NeedsInput, Some(TaskAction::Proceed))
    );

    let stopping = tasks_view(
        &recorded(),
        &[],
        &BTreeSet::new(),
        TasksContext {
            stopping: true,
            ..WORKING
        },
    );
    assert!(
        stopping.stopping
            && !stopping.can_stop
            && stopping
                .rows
                .iter()
                .all(|r| r.action != Some(TaskAction::Stop))
    );

    let reader = tasks_view(
        &recorded(),
        &[],
        &BTreeSet::new(),
        TasksContext {
            can_send: false,
            stopping: true,
            ..IDLE
        },
    );
    assert!(
        !reader.stopping && !reader.can_continue && reader.rows.iter().all(|r| r.action.is_none())
    );
}

#[test]
fn restart_run_boundary_completion_and_upstream_failures() {
    let steps = json!([
        {"id": "a", "name": "A", "depends_on": []},
        {"id": "b", "name": "B", "depends_on": ["a"]},
        {"id": "c", "name": "C", "depends_on": ["b"]}
    ]);
    let mut entries = vec![
        plan("p", 0, steps.clone()),
        status("s1", 1, "a", "started"),
        status("s2", 2, "a", "failed"),
        status("s3", 3, "a", "started"),
        status("s4", 4, "a", "done"),
    ];
    let view = tasks_view(&entries, &[], &BTreeSet::new(), IDLE);
    assert_eq!(
        view.rows[0]
            .history
            .iter()
            .map(|e| e.restarted)
            .collect::<Vec<_>>(),
        [false, false, true, false]
    );
    assert_eq!(view.rows[0].started_at, Some(103));
    assert_eq!(
        (view.rows[1].state, view.rows[1].action),
        (StepState::Ready, Some(TaskAction::Run))
    );

    entries.push(entry(json!({
        "id": "r", "position": 5, "created_at": 200, "kind": "plan_status",
        "author": {"type": "omnigent"}, "content": {"status": "started"}
    })));
    assert_eq!(
        tasks_view(&entries, &[], &BTreeSet::new(), IDLE).rows[0].state,
        StepState::Ready
    );

    let two = json!([{"id": "a", "name": "A", "depends_on": []}, {"id": "b", "name": "B", "depends_on": ["a"]}]);
    let done = vec![
        plan("p", 0, two.clone()),
        status("s1", 1, "a", "done"),
        status("s2", 2, "b", "done"),
    ];
    let list = session_task_list(&done, &[], false, false);
    assert!(is_plan_complete(
        &list.progress,
        Some(&GraphRevision::Number(0))
    ));
    assert_eq!(paused_label(&list.progress, &done, false), None);
    assert!(!tasks_view(&done, &[], &BTreeSet::new(), WORKING).can_stop);
    let reopened = [done, vec![status("s3", 3, "a", "started")]].concat();
    assert!(!is_plan_complete(
        &session_task_list(&reopened, &[], false, false).progress,
        Some(&GraphRevision::Number(0))
    ));
    let added = vec![plan("p", 0, two), status("s2", 1, "b", "done")];
    assert!(!is_plan_complete(
        &session_task_list(&added, &[], false, false).progress,
        Some(&GraphRevision::Number(5))
    ));

    let failed = vec![plan("p", 0, steps), status("s1", 1, "a", "failed")];
    let list = session_task_list(&failed, &[], false, false);
    assert_eq!(
        task_preview_text(&list.progress, None, None).as_deref(),
        Some("Failed: A")
    );
    assert_eq!(
        failed_upstream(&list.progress).get("c").map(Vec::as_slice),
        Some(&["a".to_owned()][..])
    );
    assert_eq!(
        list_names(&["A".into(), "B".into(), "C".into()]),
        "A, B and C"
    );
}

#[test]
fn native_todos_goal_previews_and_control_messages() {
    let todos = [
        native("task-1", "Read", NativeTaskStatus::Completed, None),
        native(
            "task-2",
            "Fix",
            NativeTaskStatus::InProgress,
            Some("Fixing"),
        ),
        native("task-3", "Test", NativeTaskStatus::Pending, None),
    ];
    let markers: BTreeSet<String> = ["todo-task-1-done".to_owned()].into();
    let view = tasks_view(&[], &todos, &markers, WORKING);
    assert!(
        view.native
            && view.rows[0].marker_id.as_deref() == Some("todo-task-1-done")
            && view.preview.as_deref() == Some("Fixing")
    );
    assert_eq!(
        tasks_view(&[], &todos, &markers, IDLE).preview.as_deref(),
        Some("Stopped: Fix")
    );
    assert!(
        tasks_view(
            &recorded(),
            &todos,
            &markers,
            TasksContext {
                journal_read: false,
                ..WORKING
            }
        )
        .native
    );
    assert!(!tasks_view(&recorded(), &todos, &markers, WORKING).native);

    let steps = json!([
        {"id": "a", "name": "A", "goal": "**Inputs:** change.\n\n- Fix\n- Ship", "depends_on": []},
        {"id": "b", "name": "B", "goal": "---", "depends_on": ["a"]}
    ]);
    let preview = tasks_view(&[plan("p", 0, steps)], &[], &BTreeSet::new(), IDLE);
    assert_eq!(
        preview.rows[0].detail,
        Some(TaskDetail::Ready {
            goal: Some("Inputs: change. Fix · Ship".into())
        })
    );
    assert_eq!(preview.rows[1].detail, None);

    assert!(
        task_action_message(TaskAction::Run, "Build")
            .unwrap()
            .starts_with("Run the task \"Build\"")
    );
    assert!(
        task_action_message(TaskAction::Retry, "Build")
            .unwrap()
            .starts_with("Retry the task \"Build\"")
    );
    assert!(
        task_action_message(TaskAction::Proceed, "Build")
            .unwrap()
            .starts_with("It's fine to continue the task \"Build\"")
    );
    assert_eq!(task_action_message(TaskAction::Stop, "Build"), None);
    assert!(continue_plan_message(Some("Ship")).starts_with("Continue the plan \"Ship\""));
    assert!(is_stop_plan_message(&stop_plan_message(None)));
    assert!(is_stop_plan_message(&format!(
        "  {}\n",
        stop_plan_message(Some("Ship \"it\""))
    )));
    assert!(!is_stop_plan_message(&continue_plan_message(None)));
}
