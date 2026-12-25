//! Where a workflow's runs stand, for their rows.

use super::{RunProgress, RunSessionStatus, RunStarter, WorkflowRun};
use crate::macros::{build, choose, fmt, lut, methods, pub_enums, pub_structs};
use crate::session_journal::tasks::{
    StepProgress, StepState, is_plan_complete, paused_label_at, step_progress,
};
use crate::session_journal::view::{TaskAction, TasksContext, task_action};
use crate::session_journal::{GraphRevision, JournalEntry, plan_graph_revision};

pub_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum RunStateKind { Waiting, Done, Running, Failed, Stopped }
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum PlanRunControl { Play, Stop, Stopping }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct RunState { pub kind: RunStateKind, pub label: String }
}

methods! {
    #[must_use] pub const fn is_run_launching(run: &WorkflowRun) -> bool => "Session waits on a launching sandbox." { run.is_current && run.sandbox_launching }
    #[must_use] #[cfg_attr(feature = "uniffi", uniffi::export(name = "is_workflow_run_working"))] pub fn is_run_working(run: &WorkflowRun) -> bool => "Whether the run's turn, background work, or sandbox launch is active." {
        is_run_launching(run) || (run.is_current && (run.session_status == RunSessionStatus::Running || run.background_work_running))
    }
    #[must_use] pub fn run_step_progress(run: &WorkflowRun, session_working: bool) -> Vec<StepProgress> => "Where each of the run's steps stands." {
        step_progress(&run.steps, &run.statuses, run.is_current && session_working, false)
    }
    #[must_use] pub fn run_step_actions(run: &WorkflowRun, session_working: bool, stopping: bool, owned: bool) -> Vec<(StepProgress, Option<TaskAction>)> => "Each run step with its menu action." {
        let ctx = build! { TasksContext { session_working: run.is_current && session_working, awaiting_user: false, can_send: owned && run.is_current && !run.archived, journal_read: true, stopping } };
        run_step_progress(run, session_working).into_iter().map(|i| { let a = task_action(&i, ctx); (i, a) }).collect()
    }
    #[must_use] #[cfg_attr(feature = "uniffi", uniffi::export(name = "describe_workflow_run"))] pub fn describe_run(run: &WorkflowRun, session_working: bool) -> RunState => "Where a run stands for its row." {
        let RunProgress { total, done, needs_input, failed, .. } = run.progress;
        let counted = fmt! { "{done} of {total} done" };
        let unknown_active = run.plan_graph_revision.is_none() && run.is_current && session_working;
        let complete = run.plan_graph_revision.as_ref().is_some_and(|r| is_plan_complete(&run_step_progress(run, session_working), Some(r)));
        let state = |kind, label: String| build! { RunState { kind, label } };
        if complete || (!unknown_active && total > 0 && done == total) {
            return state(RunStateKind::Done, choose! { failed > 0 => fmt! { "Finished, {failed} failed" }; "Done".to_owned() });
        }
        if needs_input > 0 { return state(RunStateKind::Waiting, "Waiting for you".to_owned()); }
        if run.is_current && session_working { return state(RunStateKind::Running, counted); }
        if failed > 0 { return state(RunStateKind::Failed, fmt! { "Failed \u{b7} {counted}" }); }
        if run.is_current && run.session_status == RunSessionStatus::Failed { return state(RunStateKind::Failed, fmt! { "Session failed \u{b7} {counted}" }); }
        state(RunStateKind::Stopped, counted)
    }
    #[must_use] pub fn plan_run_control(progress: &[StepProgress], entries: &[JournalEntry], session_working: bool, revision: Option<&GraphRevision>, stopping: bool) -> Option<PlanRunControl> => "The control a plan shows." {
        let stop = choose! { stopping => PlanRunControl::Stopping; PlanRunControl::Stop };
        if session_working && revision.is_none() { return Some(stop); }
        if revision.is_some_and(|r| is_plan_complete(progress, Some(r))) { return None; }
        if session_working { return Some(stop); }
        let from_entries = plan_graph_revision(entries);
        paused_label_at(progress, entries, false, revision.or(from_entries.as_ref())).map(|_| PlanRunControl::Play)
    }
    #[must_use] #[cfg_attr(feature = "uniffi", uniffi::export(name = "workflow_run_control"))] pub fn run_control(run: &WorkflowRun, session_working: bool, stopping: bool, owned: bool) -> Option<PlanRunControl> => "Run button for an owned, current, unarchived run." {
        if !run.is_current || run.archived || !owned { return None; }
        plan_run_control(&run_step_progress(run, session_working), &run.statuses, session_working, run.plan_graph_revision.as_ref(), stopping)
    }
    #[must_use] pub fn run_starter_shown(run: &WorkflowRun, parent_session_id: Option<&str>) -> Option<RunStarter> => "`Started by` session, omitted when matching parent." {
        run.started_by.as_ref().filter(|s| Some(s.session_id.as_str()) != parent_session_id).cloned()
    }
    #[must_use] #[cfg_attr(feature = "uniffi", uniffi::export)] pub fn merge_descendant_runs(run: &WorkflowRun, more: &[WorkflowRun]) -> Vec<WorkflowRun> => "Merged descendant runs, keeping latest copy in first position." {
        let mut merged: Vec<WorkflowRun> = Vec::new();
        for d in run.descendant_runs.iter().chain(more) {
            lut! { merged.iter_mut().find(|k| k.id == d.id); Some(k) => k.clone_from(d); None => merged.push(d.clone()); }
        }
        merged
    }
    #[must_use] #[cfg_attr(feature = "uniffi", uniffi::export(name = "descendant_runs_active"))] pub fn descendants_active(run: &WorkflowRun, descendants: &[WorkflowRun]) -> bool => "Whether `Ran N workflows` starts open." {
        is_run_working(run) || run.descendant_runs_active || descendants.iter().any(|d| is_run_working(d) || d.progress.needs_input > 0)
    }
    #[must_use] #[cfg_attr(feature = "uniffi", uniffi::export)] pub fn ran_workflows_label(count: u32) -> String => "`Ran 3 workflows`." {
        fmt! { "Ran {count} {}", choose! { count == 1 => "workflow"; "workflows" } }
    }
    #[must_use] #[cfg_attr(feature = "uniffi", uniffi::export(name = "workflow_run_glyph_state"))] pub const fn run_glyph_state(kind: RunStateKind) -> StepState => "Step state borrowed for a run's glyph." {
        lut! { kind;
            RunStateKind::Running => StepState::Running; RunStateKind::Waiting => StepState::NeedsInput;
            RunStateKind::Done => StepState::Done; RunStateKind::Failed => StepState::Failed; RunStateKind::Stopped => StepState::Stopped;
        }
    }
}
