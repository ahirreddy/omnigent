//! Saved workflows: the lists, a workflow's page, its runs and who it is shared with.
//!
//! Records mirror `omnigent_core::workflows`; what a run's row says, the plan's proposal, the
//! messages that run and save workflows and the steps' graph are computed there.

use omnigent_core::session_journal as journal;
pub use omnigent_core::workflows::graph::{StepEdge, StepNode, StepsLayout};
pub use omnigent_core::workflows::proposal::{
    DescriptionEdit, DescriptionWrite, PlanProposal, SourcePosition,
};
pub use omnigent_core::workflows::runs::{PlanRunControl, RunState, RunStateKind};
use omnigent_core::workflows::{self as core, proposal, runs};
pub use omnigent_core::workflows::{
    RunProgress, RunSessionStatus, RunStarter, SavedWorkflow, SavedWorkflowRun, WorkflowDetail,
    WorkflowPage, WorkflowRun, WorkflowRunPage,
};

use crate::automations::AutomationGrant;
use crate::client::ClientCore;
use crate::macros::session_methods;
use crate::session_journal::{JournalEntry, PlanStep, StepState, TaskAction};

/// One of a run's steps, for its strip and its graph.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct RunStep {
    /// The step's id.
    pub id: String,
    /// Its place in the plan, from 1.
    pub number: u32,
    /// Its name.
    pub name: String,
    /// Where it stands.
    pub state: StepState,
    /// Its description in Markdown.
    pub goal: Option<String>,
    /// What its menu offers; `nil` for none.
    pub action: Option<TaskAction>,
    /// The menu item's title ("Run", "Continue", "Retry", "Stop").
    pub action_title: Option<String>,
}

/// Each of the run's steps, where it stands and what its menu offers.
#[uniffi::export]
#[must_use]
pub fn workflow_run_steps(
    run: WorkflowRun,
    session_working: bool,
    stopping: bool,
    owned: bool,
) -> Vec<RunStep> {
    runs::run_step_actions(&run, session_working, stopping, owned)
        .into_iter()
        .zip(1_u32..)
        .map(|((item, action), number)| RunStep {
            id: item.step.id,
            number,
            name: item.step.name,
            state: item.state,
            goal: item.step.goal,
            action,
            action_title: action.map(|action| action.title().to_owned()),
        })
        .collect()
}

/// The session a run names under "Started by"; none below the session that started it.
#[uniffi::export]
#[must_use]
pub fn workflow_run_starter_shown(
    run: WorkflowRun,
    parent_session_id: Option<String>,
) -> Option<RunStarter> {
    runs::run_starter_shown(&run, parent_session_id.as_deref())
}

/// The control the Tasks tab's plan shows over `entries`, the journal read.
#[uniffi::export]
#[must_use]
pub fn plan_run_control(
    entries: Vec<JournalEntry>,
    session_working: bool,
    awaiting_user: bool,
    stopping: bool,
) -> Option<PlanRunControl> {
    let plan = journal::current_plan(&entries)?;
    let progress =
        journal::tasks::step_progress(&plan.steps, &entries, session_working, awaiting_user);
    let revision = journal::plan_graph_revision(&entries);
    runs::plan_run_control(
        &progress,
        &entries,
        session_working,
        revision.as_ref(),
        stopping,
    )
}

/// The current plan's steps among `entries`; empty without a plan.
#[uniffi::export]
#[must_use]
pub fn journal_plan_steps(entries: Vec<JournalEntry>) -> Vec<PlanStep> {
    journal::current_plan(&entries)
        .map(|plan| plan.steps.clone())
        .unwrap_or_default()
}

/// What saving an edited description does.
#[uniffi::export]
#[must_use]
pub fn workflow_description_edit(
    draft: String,
    current: String,
    proposed: Option<String>,
) -> DescriptionEdit {
    proposal::description_edit(&draft, &current, proposed.as_deref())
}

/// What a harness types before a skill's name: `$` for Codex's own CLI, else `/`.
#[uniffi::export]
#[must_use]
pub fn skill_invocation_prefix(harness: Option<String>) -> String {
    omnigent_core::slash::skill_invocation_prefix(harness.as_deref()).to_owned()
}

/// Which workflow skills a skill list offers: Run a workflow needs `workflow`, Save as workflow
/// `save-workflow`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, uniffi::Record)]
pub struct WorkflowSkills {
    /// The `workflow` skill.
    pub runs: bool,
    /// The `save-workflow` skill.
    pub saves: bool,
}

/// The workflow skills among `skill_names`.
#[uniffi::export]
#[must_use]
pub fn workflow_skills(skill_names: Vec<String>) -> WorkflowSkills {
    WorkflowSkills {
        runs: skill_names.iter().any(|name| name == core::WORKFLOW_SKILL),
        saves: skill_names
            .iter()
            .any(|name| name == core::SAVE_WORKFLOW_SKILL),
    }
}

session_methods! {
    /// One page of the caller's workflows, drafts included.
    async fn workflows(after: Option<String>) -> WorkflowPage => |s| s.workflows(after.as_deref());
    /// One page of the workflows shared with the caller.
    async fn shared_workflows(after: Option<String>) -> WorkflowPage
        => |s| s.shared_workflows(after.as_deref());
    /// A workflow with its steps.
    async fn workflow(id: String) -> WorkflowDetail => |s| s.workflow(&id);
    /// Saves a draft with no steps.
    async fn create_workflow_draft(name: String, description: String) -> WorkflowDetail
        => |s| s.create_workflow_draft(&name, &description);
    /// Copies a workflow's saved plan into a new one of the caller's.
    async fn clone_workflow(id: String) -> WorkflowDetail => |s| s.clone_workflow(&id);
    /// Applies a reviewed proposal's steps and, when given, its description.
    async fn save_workflow_plan(
        id: String,
        steps: Vec<PlanStep>,
        description: Option<DescriptionWrite>,
    ) -> WorkflowDetail => |s| s.save_workflow_plan(&id, &steps, description.as_ref());
    /// Replaces the description with the user's own wording.
    async fn save_workflow_description(id: String, description: String) -> WorkflowDetail
        => |s| s.save_workflow_description(&id, &description);
    /// Keeps `session_id` as the workflow's planning chat.
    async fn set_workflow_planning_session(id: String, session_id: String) -> WorkflowDetail
        => |s| s.set_workflow_planning_session(&id, &session_id);
    /// Deletes one of the caller's workflows.
    async fn delete_workflow(id: String) -> () => |s| s.delete_workflow(&id);
    /// One page of a workflow's runs, newest first; only `session_id`'s when given.
    async fn workflow_runs(
        id: String,
        before: Option<String>,
        session_id: Option<String>,
    ) -> WorkflowRunPage => |s| s.workflow_runs(&id, before.as_deref(), session_id.as_deref());
    /// The workflow runs below a run, after `after`.
    async fn workflow_run_descendants(
        workflow_id: String,
        run_id: String,
        session_id: String,
        after: Option<String>,
    ) -> WorkflowRunPage
        => |s| s.workflow_run_descendants(&workflow_id, &run_id, &session_id, after.as_deref());
    /// Where a journal entry sits in a session's journal; `nil` when it doesn't hold it.
    async fn journal_entry_position(session_id: String, entry_id: String) -> Option<i64>
        => |s| s.journal_entry_position(&session_id, &entry_id);
    /// Everyone a workflow is shared with; only its owner may list them.
    async fn workflow_grants(id: String) -> Vec<AutomationGrant> => |s| s.workflow_grants(&id);
    /// Shares a workflow with `user_id`, who may view, run and copy it. Never retried.
    async fn grant_workflow_access(id: String, user_id: String) -> ()
        => |s| s.grant_workflow_access(&id, &user_id);
    /// Sends `text` to a workflow run's session, limited to that run. Never retried.
    async fn send_workflow_run_message(
        session_id: String,
        workflow_run_id: String,
        text: String,
    ) -> () => unit |s| s.send_workflow_run_message(&session_id, &workflow_run_id, &text);
    /// Stops sharing a workflow with `user_id`. Never retried.
    async fn revoke_workflow_access(id: String, user_id: String) -> ()
        => |s| s.revoke_workflow_access(&id, &user_id);
}
