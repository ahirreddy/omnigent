//! Where a session's tasks stand: a plan's steps, or the agent's own task list when the session has no plan (`web/src/lib/sessionJournal.ts`).

use std::collections::{BTreeMap, BTreeSet};

use super::{
    GraphRevision, JournalEntry, JournalEntryKind, PlanStep, StepStatus, current_plan,
    plan_graph_revision,
};
use crate::macros::{build, choose, enum_table, lut, methods, pub_enums, pub_structs};

pub_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum StepState { Waiting, Ready, Running, Stopped, NeedsInput, Done, Failed }
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum NativeTaskStatus { Pending, InProgress, Completed }
    #[derive(Debug, Clone, Copy, PartialEq, Eq)] pub enum PausedLabel { Stopped, RunEnded }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct NativeTask { pub id: String, pub content: String, pub status: NativeTaskStatus, pub active_form: Option<String> }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct StepProgress { pub step: PlanStep, pub state: StepState, pub status: Option<JournalEntry>, pub started_at: Option<i64>, pub native: bool, pub active_form: Option<String> }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct SessionTaskList { pub plan: Option<JournalEntry>, pub progress: Vec<StepProgress>, pub native: bool }
}

enum_table! {
    impl StepState;
    /// The web's `STATE_LABELS`.
    #[must_use] pub const fn label;
    { Waiting => "Not started", Ready => "Ready", Running => "Running", Stopped => "Stopped", NeedsInput => "Waiting for you", Done => "Done", Failed => "Failed" }
}

enum_table! {
    impl PausedLabel;
    /// What the list says.
    #[must_use] pub const fn text;
    { Stopped => "Stopped", RunEnded => "Run ended" }
}

fn attempt_start<'a>(statuses: &[&'a JournalEntry]) -> Option<&'a JournalEntry> {
    let last = statuses.len().checked_sub(1)?;
    for (i, entry) in statuses.iter().enumerate().rev() {
        match entry.status {
            Some(StepStatus::Started) => return Some(entry),
            Some(StepStatus::Done | StepStatus::Failed) if i < last => return None,
            _ => {}
        }
    }
    None
}

methods! {
    #[must_use] pub fn is_restart(entry: &JournalEntry, earlier: &[&JournalEntry]) -> bool => "Whether `entry` restarts its step: a start after the step was done or failed." {
        entry.status == Some(StepStatus::Started)
            && earlier.iter().rev().find(|o| o.step == entry.step && o.status.is_some())
                .is_some_and(|p| matches!(p.status, Some(StepStatus::Done | StepStatus::Failed)))
    }
    fn statuses_by_step(entries: &[JournalEntry]) -> BTreeMap<&str, Vec<&JournalEntry>> {
        let mut statuses: BTreeMap<&str, Vec<&JournalEntry>> = BTreeMap::new();
        for e in entries {
            if e.kind == JournalEntryKind::PlanStatus { statuses.clear(); continue; }
            if e.kind == JournalEntryKind::Status && e.status.is_some() && let Some(step) = e.step.as_deref() {
                statuses.entry(step).or_default().push(e);
            }
        }
        statuses
    }
    #[must_use] pub fn step_progress(steps: &[PlanStep], entries: &[JournalEntry], session_working: bool, awaiting_user: bool) -> Vec<StepProgress> => "Where each step stands, in the given order." {
        let statuses = statuses_by_step(entries);
        let mut progress: Vec<StepProgress> = steps.iter().map(|step| {
            let history = statuses.get(step.id.as_str()).map_or(&[][..], Vec::as_slice);
            let status = history.last().copied();
            let state = lut! { status.and_then(|e| e.status);
                Some(StepStatus::Started) if awaiting_user => StepState::NeedsInput;
                Some(StepStatus::Started) if session_working => StepState::Running;
                Some(StepStatus::Started) => StepState::Stopped;
                Some(StepStatus::Done) => StepState::Done;
                Some(StepStatus::NeedsInput) => StepState::NeedsInput;
                Some(StepStatus::Failed) => StepState::Failed;
                None => StepState::Waiting;
            };
            build! { StepProgress { step: step.clone(), state, status: status.cloned(), started_at: attempt_start(history).map(|e| e.created_at), native: false, active_form: None } }
        }).collect();
        let done: BTreeSet<String> = progress.iter().filter(|i| i.state == StepState::Done).map(|i| i.step.id.clone()).collect();
        for item in &mut progress {
            if item.state == StepState::Waiting && item.step.depends_on.iter().all(|id| done.contains(id)) { item.state = StepState::Ready; }
        }
        progress
    }
    #[must_use] pub fn steps_without_plan(entries: &[JournalEntry]) -> Vec<PlanStep> => "The steps to show when the agent wrote statuses but no plan." {
        let mut ids: Vec<&str> = Vec::new();
        for e in entries {
            if e.kind == JournalEntryKind::Status && let Some(s) = e.step.as_deref() && !ids.contains(&s) { ids.push(s); }
        }
        ids.into_iter().map(|id| PlanStep { id: id.to_owned(), name: id.to_owned(), goal: None, depends_on: vec![] }).collect()
    }
    #[must_use] pub fn failed_upstream(progress: &[StepProgress]) -> BTreeMap<String, Vec<String>> => "The tasks that cannot start because a task they wait on failed." {
        let by_id: BTreeMap<&str, &StepProgress> = progress.iter().map(|i| (i.step.id.as_str(), i)).collect();
        let mut blocked = BTreeMap::new();
        for item in progress.iter().filter(|i| i.state == StepState::Waiting) {
            let (mut failed, mut seen) = (Vec::new(), BTreeSet::new());
            let mut pending: std::collections::VecDeque<&str> = item.step.depends_on.iter().map(String::as_str).collect();
            while let Some(id) = pending.pop_front() {
                if !seen.insert(id) { continue; }
                match by_id.get(id) {
                    Some(u) if u.state == StepState::Failed => failed.push(id.to_owned()),
                    Some(u) if u.state == StepState::Waiting => pending.extend(u.step.depends_on.iter().map(String::as_str)),
                    _ => {}
                }
            }
            if !failed.is_empty() { blocked.insert(item.step.id.clone(), failed); }
        }
        blocked
    }
    #[must_use] pub fn tally(progress: &[StepProgress], state: StepState) -> usize => "How many tasks are in `state`." { progress.iter().filter(|i| i.state == state).count() }
    #[must_use] pub fn finished_task_count(progress: &[StepProgress]) -> usize => "How many tasks are finished: done or failed." { tally(progress, StepState::Done) + tally(progress, StepState::Failed) }
    #[must_use] pub fn is_plan_complete(progress: &[StepProgress], revision: Option<&GraphRevision>) -> bool => "Whether the plan is complete." {
        let deps: BTreeSet<&str> = progress.iter().flat_map(|i| i.step.depends_on.iter().map(String::as_str)).collect();
        let by_id: BTreeMap<&str, &StepProgress> = progress.iter().map(|i| (i.step.id.as_str(), i)).collect();
        let mut finals = progress.iter().filter(|i| !deps.contains(i.step.id.as_str())).peekable();
        finals.peek().is_some() && finals.all(|i| final_step_complete(i, &by_id, revision))
    }
    fn final_step_complete(item: &StepProgress, by_id: &BTreeMap<&str, &StepProgress>, revision: Option<&GraphRevision>) -> bool {
        if item.state != StepState::Done { return false; }
        let status = item.status.as_ref();
        let graph_changed = status.is_some_and(|s| lut! { revision;
            Some(GraphRevision::Number(pos)) => *pos > s.position;
            Some(text @ GraphRevision::Text(_)) => s.graph_revision.as_ref() != Some(text);
            None => false;
        });
        let (mut pending, mut seen): (Vec<&str>, BTreeSet<&str>) = (item.step.depends_on.iter().map(String::as_str).collect(), BTreeSet::new());
        while let Some(id) = pending.pop() {
            if !seen.insert(id) { continue; }
            let Some(up) = by_id.get(id) else { continue; };
            let newer = up.status.as_ref().zip(status).is_some_and(|(u, l)| u.position > l.position);
            if up.state != StepState::Done && (graph_changed || newer) { return false; }
            pending.extend(up.step.depends_on.iter().map(String::as_str));
        }
        true
    }
    #[must_use] pub fn native_task_progress(tasks: &[NativeTask], session_working: bool, awaiting_user: bool) -> Vec<StepProgress> => "Where each item of the agent's own list stands." {
        tasks.iter().map(|t| {
            let state = lut! { t.status;
                NativeTaskStatus::Completed => StepState::Done;
                NativeTaskStatus::InProgress if awaiting_user => StepState::NeedsInput;
                NativeTaskStatus::InProgress if session_working => StepState::Running;
                NativeTaskStatus::InProgress => StepState::Stopped;
                NativeTaskStatus::Pending => StepState::Waiting;
            };
            let active_form = t.active_form.as_ref().filter(|f| t.status == NativeTaskStatus::InProgress && !f.is_empty() && **f != t.content).cloned();
            build! { StepProgress { step: PlanStep { id: t.id.clone(), name: t.content.clone(), goal: None, depends_on: vec![] }, state, status: None, started_at: None, native: true, active_form } }
        }).collect()
    }
    #[must_use] pub fn session_task_list(entries: &[JournalEntry], native_tasks: &[NativeTask], session_working: bool, awaiting_user: bool) -> SessionTaskList => "The tasks to show." {
        let plan = current_plan(entries);
        let steps = plan.map_or_else(|| steps_without_plan(entries), |p| p.steps.clone());
        if steps.is_empty() {
            return SessionTaskList { plan: None, progress: native_task_progress(native_tasks, session_working, awaiting_user), native: true };
        }
        SessionTaskList { plan: plan.cloned(), progress: step_progress(&steps, entries, session_working, awaiting_user), native: false }
    }
    #[must_use] pub fn paused_label(progress: &[StepProgress], entries: &[JournalEntry], session_working: bool) -> Option<PausedLabel> => "What an idle list says when it has tasks the agent could run and none waits for the user." {
        paused_label_at(progress, entries, session_working, plan_graph_revision(entries).as_ref())
    }
    #[must_use] pub fn paused_label_at(progress: &[StepProgress], entries: &[JournalEntry], session_working: bool, revision: Option<&GraphRevision>) -> Option<PausedLabel> => "[`paused_label`] for a plan whose graph revision is known apart from `entries`." {
        let complete = revision.is_some_and(|r| is_plan_complete(progress, Some(r)));
        if session_working || complete || progress.iter().any(|i| i.state == StepState::NeedsInput) { return None; }
        let runnable = progress.iter().any(|i| matches!(i.state, StepState::Ready | StepState::Stopped) || (i.native && i.state == StepState::Waiting));
        if !runnable { return None; }
        Some(choose! { entries.last().is_some_and(|e| e.scheduled_task_run_id.is_some()) => PausedLabel::RunEnded; PausedLabel::Stopped })
    }
    #[must_use] pub fn task_preview_text(progress: &[StepProgress], paused: Option<PausedLabel>, revision: Option<&GraphRevision>) -> Option<String> => "The chat's one-line task preview after \"Tasks 3/7\"." {
        if progress.is_empty() { return None; }
        let failed = tally(progress, StepState::Failed);
        let finished = choose! { failed == 0 => "All done".to_owned(); format!("Finished, {failed} failed") };
        let live_prompt = progress.iter().any(|i| i.state == StepState::NeedsInput && i.status.as_ref().and_then(|s| s.status) == Some(StepStatus::Started));
        if !live_prompt && is_plan_complete(progress, revision) { return Some(finished); }
        for state in [StepState::NeedsInput, StepState::Running, StepState::Stopped, StepState::Ready, StepState::Waiting] {
            let Some(item) = progress.iter().find(|i| i.state == state) else { continue; };
            let name = &item.step.name;
            match state {
                StepState::NeedsInput => return Some(format!("{}: {name}", super::WAITING_FOR_YOU)),
                StepState::Running => return Some(item.active_form.clone().unwrap_or_else(|| name.clone())),
                StepState::Stopped => return Some(format!("Stopped: {name}")),
                StepState::Waiting => {
                    let blocked = failed_upstream(progress);
                    if let Some(f) = blocked.get(&item.step.id).and_then(|ids| ids.first()).and_then(|id| progress.iter().find(|c| &c.step.id == id)) {
                        return Some(format!("Failed: {}", f.step.name));
                    }
                }
                _ => {}
            }
            return Some(paused.map_or_else(|| format!("Next: {name}"), |p| format!("{} \u{b7} Next: {name}", p.text())));
        }
        Some(finished)
    }
    #[must_use] pub fn journal_marker_id(entry_id: &str) -> String => "The chat marker id for a journal entry." { format!("journal-{entry_id}") }
    #[must_use] pub fn todo_marker_id(task_id: &str, status: &str) -> String => "The chat marker id for one of the agent's own tasks reaching `status`." { format!("todo-{task_id}-{status}") }
    #[must_use] pub fn task_marker_target(item: &StepProgress) -> Option<String> => "The chat marker a task links to." {
        if !item.native { return item.status.as_ref().map(|s| journal_marker_id(&s.id)); }
        lut! { item.state;
            StepState::Done => Some(todo_marker_id(&item.step.id, "done"));
            StepState::Running | StepState::Stopped | StepState::NeedsInput => Some(todo_marker_id(&item.step.id, "started"));
            _ => None;
        }
    }
}
