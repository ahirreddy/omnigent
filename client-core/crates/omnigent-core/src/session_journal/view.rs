//! What the Tasks tab shows, row by row (`web/src/shell/TasksPanel.tsx`).

use std::collections::BTreeSet;

use super::tasks::{
    NativeTask, PausedLabel, StepProgress, StepState, failed_upstream, finished_task_count,
    is_plan_complete, is_restart, paused_label, session_task_list, tally, task_marker_target,
    task_preview_text,
};
use super::{JournalEntry, JournalEntryKind, StepStatus, plan_graph_revision, plan_workflow_id};
use crate::macros::{build, choose, fmt, lut, methods, pub_enums, pub_structs};
use crate::markdown_preview::markdown_preview_text;

pub_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum TaskAction { Run, Continue, Proceed, Retry, Stop }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum TaskDetail {
        Text { text: String }, CantStart { failed: String }, Ready { goal: Option<String> },
        WaitingForYou { text: String }, Started { at: i64, text: Option<String> }
    }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct TaskHistoryEntry {
        pub id: String, pub status: StepStatus, pub label: String, pub text: Option<String>, pub created_at: i64, pub restarted: bool,
    }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct TaskRow {
        pub id: String, pub number: u32, pub name: String, pub state: StepState, pub state_label: String,
        pub native: bool, pub detail: Option<TaskDetail>, pub goal: Option<String>, pub ended_at: Option<i64>,
        pub started_at: Option<i64>, pub counts_up: bool, pub action: Option<TaskAction>,
        pub action_title: Option<String>, pub marker_id: Option<String>, pub failed_names: Vec<String>,
        pub depends_on_names: Vec<String>, pub pending_names: Vec<String>, pub history: Vec<TaskHistoryEntry>,
    }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct TaskCount {
        pub state: StepState, pub text: String,
    }
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Default)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] #[allow(clippy::struct_excessive_bools, reason = "independent facts the app knows about the session")] pub struct TasksContext {
        pub session_working: bool, pub awaiting_user: bool, pub can_send: bool, pub journal_read: bool, #[cfg_attr(feature = "uniffi", uniffi(default))] pub stopping: bool,
    }
    #[allow(clippy::struct_excessive_bools, reason = "independent facts the tab shows; mirrored one to one as an FFI record")] #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct TasksView {
        pub plan_name: Option<String>, pub workflow_id: Option<String>, pub from_plan: bool, pub native: bool, pub updated_at: Option<i64>,
        pub summary: String, #[cfg_attr(feature = "uniffi", uniffi(default))] pub finished: u32,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub preview: Option<String>,
        pub counts: Vec<TaskCount>, pub paused: Option<String>, pub can_stop: bool,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub stopping: bool,
        pub can_continue: bool, pub rows: Vec<TaskRow>,
    }
}

impl TaskAction {
    methods! {
        #[must_use] pub const fn title(self) -> &'static str => "Menu item title." {
            lut! { self; Self::Run => "Run"; Self::Continue | Self::Proceed => "Continue"; Self::Retry => "Retry"; Self::Stop => "Stop"; }
        }
    }
}

methods! {
    #[must_use] pub fn list_names(names: &[String]) -> String => "`A`, `A and B`, `A, B and C`." {
        lut! { names; [] => String::new(); [only] => only.clone(); [head @ .., last] => fmt! { "{} and {last}", head.join(", ") }; }
    }
    fn goal_preview(item: &StepProgress) -> Option<String> {
        let p = markdown_preview_text(item.step.goal.as_deref()?);
        (!p.is_empty()).then_some(p)
    }
    fn detail(item: &StepProgress, failed: &[String]) -> Option<TaskDetail> {
        let text = item.status.as_ref().and_then(|s| s.text.clone());
        Some(lut! { item.state;
            StepState::Waiting if failed.is_empty() => TaskDetail::Text { text: goal_preview(item)? };
            StepState::Waiting => TaskDetail::CantStart { failed: list_names(failed) };
            StepState::Ready => TaskDetail::Ready { goal: goal_preview(item) };
            StepState::NeedsInput => TaskDetail::WaitingForYou { text: text.unwrap_or_else(|| "Respond in the chat".to_owned()) };
            StepState::Stopped => lut! { &item.status;
                None => TaskDetail::Text { text: item.active_form.clone()? };
                Some(s) => build! { TaskDetail::Started { at: s.created_at, text: text.filter(|t| !t.is_empty()) } };
            };
            _ => TaskDetail::Text { text: text.or_else(|| item.active_form.clone())? };
        })
    }
    fn history(item: &StepProgress, entries: &[JournalEntry]) -> Vec<TaskHistoryEntry> {
        if item.native { return vec![]; }
        let rec: Vec<_> = entries.iter().filter(|e| e.step.as_deref() == Some(item.step.id.as_str()) && e.kind == JournalEntryKind::Status && e.status.is_some()).collect();
        rec.iter().enumerate().filter_map(|(i, e)| {
            let status = e.status?;
            Some(build! { TaskHistoryEntry {
                id: e.id.clone(), status, label: status.label().to_owned(),
                text: e.text.clone().filter(|t| !t.is_empty()),
                created_at: e.created_at, restarted: is_restart(e, rec.get(..i).unwrap_or_default()),
            } })
        }).collect()
    }
    pub(crate) fn task_action(item: &StepProgress, context: TasksContext) -> Option<TaskAction> {
        if !context.can_send { return None; }
        lut! { item.state;
            StepState::Running => (context.session_working && !context.stopping).then_some(TaskAction::Stop);
            StepState::Ready => Some(TaskAction::Run); StepState::Stopped => Some(TaskAction::Continue);
            StepState::NeedsInput => Some(TaskAction::Proceed); StepState::Failed => Some(TaskAction::Retry);
            StepState::Waiting | StepState::Done => None;
        }
    }
    #[must_use] pub fn tasks_view(entries: &[JournalEntry], native_tasks: &[NativeTask], native_markers: &BTreeSet<String>, context: TasksContext) -> TasksView => "The Tasks tab for a session." {
        let entries = choose! { context.journal_read => entries; &[] };
        let list = session_task_list(entries, native_tasks, context.session_working, context.awaiting_user);
        let progress = &list.progress;
        let name_of = |id: &String| progress.iter().find(|i| i.step.id == *id).map_or_else(|| id.clone(), |i| i.step.name.clone());
        let blocked = failed_upstream(progress);
        let done: BTreeSet<&str> = progress.iter().filter(|i| i.state == StepState::Done).map(|i| i.step.id.as_str()).collect();
        let rows = progress.iter().zip(1_u32..).map(|(item, number)| {
            let failed_names: Vec<_> = blocked.get(&item.step.id).map(|ids| ids.iter().map(name_of).collect()).unwrap_or_default();
            let marker_id = task_marker_target(item).filter(|t| !item.native || native_markers.contains(t));
            let started = item.status.as_ref().and_then(|s| s.status);
            let action = task_action(item, context);
            build! { TaskRow {
                id: item.step.id.clone(), number, name: item.step.name.clone(), state: item.state,
                state_label: item.state.label().to_owned(), native: item.native,
                detail: detail(item, &failed_names), goal: item.step.goal.clone(),
                ended_at: matches!(item.state, StepState::Done | StepState::Failed).then(|| item.status.as_ref().map(|s| s.created_at)).flatten(),
                started_at: item.started_at,
                counts_up: item.started_at.is_some() && (item.state == StepState::Running || (item.state == StepState::NeedsInput && started == Some(StepStatus::Started))),
                action, action_title: action.map(|a| a.title().to_owned()), marker_id, failed_names,
                depends_on_names: item.step.depends_on.iter().map(name_of).collect(),
                pending_names: item.step.depends_on.iter().filter(|id| !done.contains(id.as_str())).map(name_of).collect(),
                history: history(item, entries),
            } }
        }).collect();
        header(&list, entries, context, rows)
    }
    fn header(list: &super::tasks::SessionTaskList, entries: &[JournalEntry], context: TasksContext, rows: Vec<TaskRow>) -> TasksView {
        let (progress, total, finished) = (&list.progress, list.progress.len(), finished_task_count(&list.progress));
        let summary = if tally(progress, StepState::Done) == total { fmt! { "All {total} tasks done" } }
            else if finished == total { fmt! { "All {total} tasks finished" } }
            else { fmt! { "{finished} of {total} finished" } };
        let counts = [StepState::NeedsInput, StepState::Running, StepState::Failed].into_iter()
            .filter_map(|s| { let c = tally(progress, s); (c > 0).then(|| TaskCount { state: s, text: fmt! { "{c} {}", s.label().to_lowercase() } }) }).collect();
        let updated_at = list.plan.iter().map(|p| p.created_at)
            .chain(progress.iter().filter_map(|i| i.status.as_ref().map(|s| s.created_at))).max().filter(|u| *u > 0);
        let (paused, revision) = (paused_label(progress, entries, context.session_working), plan_graph_revision(entries));
        let complete = list.plan.is_some() && is_plan_complete(progress, revision.as_ref());
        let stopping = context.can_send && context.stopping && !complete;
        build! { TasksView {
            plan_name: list.plan.as_ref().and_then(|p| p.plan_name().map(str::to_owned)),
            workflow_id: plan_workflow_id(entries), from_plan: list.plan.is_some(), native: list.native,
            updated_at, summary, finished: u32::try_from(finished).unwrap_or(u32::MAX),
            preview: task_preview_text(progress, paused, revision.as_ref()),
            counts, paused: paused.map(|l| PausedLabel::text(l).to_owned()),
            can_stop: context.can_send && context.session_working && !complete && !stopping, stopping,
            can_continue: context.can_send && paused.is_some() && !stopping, rows,
        } }
    }
}
