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
use crate::errors::CoreError;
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

#[uniffi::export]
impl ClientCore {
    /// One page of the caller's workflows, drafts included.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: the read errors and `MalformedResponse`.
    pub async fn workflows(&self, after: Option<String>) -> Result<WorkflowPage, CoreError> {
        self.sessions()
            .workflows(after.as_deref())
            .await
            .map_err(CoreError::from)
    }

    /// One page of the workflows shared with the caller.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: the read errors and `MalformedResponse`.
    pub async fn shared_workflows(&self, after: Option<String>) -> Result<WorkflowPage, CoreError> {
        self.sessions()
            .shared_workflows(after.as_deref())
            .await
            .map_err(CoreError::from)
    }

    /// A workflow with its steps.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: `InvalidIdentifier`, the read errors (`HttpStatus` 404 for one
    /// that is gone) and `MalformedResponse`.
    pub async fn workflow(&self, id: String) -> Result<WorkflowDetail, CoreError> {
        self.sessions().workflow(&id).await.map_err(CoreError::from)
    }

    /// Saves a draft with no steps.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: `InvalidInput`, and the write errors (`Rejected` 409 for a
    /// name in use).
    pub async fn create_workflow_draft(
        &self,
        name: String,
        description: String,
    ) -> Result<WorkflowDetail, CoreError> {
        self.sessions()
            .create_workflow_draft(&name, &description)
            .await
            .map_err(CoreError::from)
    }

    /// Copies a workflow's saved plan into a new one of the caller's.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: the read and write errors.
    pub async fn clone_workflow(&self, id: String) -> Result<WorkflowDetail, CoreError> {
        self.sessions()
            .clone_workflow(&id)
            .await
            .map_err(CoreError::from)
    }

    /// Applies a reviewed proposal's steps and, when given, its description.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: `InvalidIdentifier` and the write errors.
    pub async fn save_workflow_plan(
        &self,
        id: String,
        steps: Vec<PlanStep>,
        description: Option<DescriptionWrite>,
    ) -> Result<WorkflowDetail, CoreError> {
        self.sessions()
            .save_workflow_plan(&id, &steps, description.as_ref())
            .await
            .map_err(CoreError::from)
    }

    /// Replaces the description with the user's own wording.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: `InvalidIdentifier`, `InvalidInput` and the write errors.
    pub async fn save_workflow_description(
        &self,
        id: String,
        description: String,
    ) -> Result<WorkflowDetail, CoreError> {
        self.sessions()
            .save_workflow_description(&id, &description)
            .await
            .map_err(CoreError::from)
    }

    /// Keeps `session_id` as the workflow's planning chat.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: `InvalidIdentifier` and the write errors.
    pub async fn set_workflow_planning_session(
        &self,
        id: String,
        session_id: String,
    ) -> Result<WorkflowDetail, CoreError> {
        self.sessions()
            .set_workflow_planning_session(&id, &session_id)
            .await
            .map_err(CoreError::from)
    }

    /// Deletes one of the caller's workflows.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: `InvalidIdentifier` and the write errors.
    pub async fn delete_workflow(&self, id: String) -> Result<(), CoreError> {
        self.sessions()
            .delete_workflow(&id)
            .await
            .map_err(CoreError::from)
    }

    /// One page of a workflow's runs, newest first; only `session_id`'s when given.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: `InvalidIdentifier`, the read errors and `MalformedResponse`.
    pub async fn workflow_runs(
        &self,
        id: String,
        before: Option<String>,
        session_id: Option<String>,
    ) -> Result<WorkflowRunPage, CoreError> {
        self.sessions()
            .workflow_runs(&id, before.as_deref(), session_id.as_deref())
            .await
            .map_err(CoreError::from)
    }

    /// The workflow runs below a run, after `after`.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: `InvalidIdentifier`, the read errors and `MalformedResponse`.
    pub async fn workflow_run_descendants(
        &self,
        workflow_id: String,
        run_id: String,
        session_id: String,
        after: Option<String>,
    ) -> Result<WorkflowRunPage, CoreError> {
        self.sessions()
            .workflow_run_descendants(&workflow_id, &run_id, &session_id, after.as_deref())
            .await
            .map_err(CoreError::from)
    }

    /// Where a journal entry sits in a session's journal; `nil` when it doesn't hold it.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: `InvalidIdentifier`, the read errors and `MalformedResponse`.
    pub async fn journal_entry_position(
        &self,
        session_id: String,
        entry_id: String,
    ) -> Result<Option<i64>, CoreError> {
        self.sessions()
            .journal_entry_position(&session_id, &entry_id)
            .await
            .map_err(CoreError::from)
    }

    /// Everyone a workflow is shared with; only its owner may list them.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: `InvalidIdentifier`, the read errors, `MalformedResponse` and
    /// `InvalidPagination`.
    pub async fn workflow_grants(&self, id: String) -> Result<Vec<AutomationGrant>, CoreError> {
        self.sessions()
            .workflow_grants(&id)
            .await
            .map_err(CoreError::from)
    }

    /// Shares a workflow with `user_id`, who may view, run and copy it. Never retried.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: `InvalidIdentifier` and the write errors.
    pub async fn grant_workflow_access(
        &self,
        id: String,
        user_id: String,
    ) -> Result<(), CoreError> {
        self.sessions()
            .grant_workflow_access(&id, &user_id)
            .await
            .map_err(CoreError::from)
    }

    /// Sends `text` to a workflow run's session, limited to that run (Stop and Continue on its
    /// row). Never retried.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: `InvalidIdentifier`, the write errors and `MessageDenied`.
    pub async fn send_workflow_run_message(
        &self,
        session_id: String,
        workflow_run_id: String,
        text: String,
    ) -> Result<(), CoreError> {
        self.sessions()
            .send_workflow_run_message(&session_id, &workflow_run_id, &text)
            .await
            .map(|_| ())
            .map_err(CoreError::from)
    }

    /// Stops sharing a workflow with `user_id`. Never retried.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: `InvalidIdentifier` and the write errors.
    pub async fn revoke_workflow_access(
        &self,
        id: String,
        user_id: String,
    ) -> Result<(), CoreError> {
        self.sessions()
            .revoke_workflow_access(&id, &user_id)
            .await
            .map_err(CoreError::from)
    }
}
