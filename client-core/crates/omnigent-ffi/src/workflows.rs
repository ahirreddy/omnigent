//! Saved workflows: the lists, a workflow's page, its runs and who it is shared with.
//!
//! Records mirror `omnigent_core::workflows`; what a run's row says, the plan's proposal, the
//! messages that run and save workflows and the steps' graph are computed there.

use omnigent_core::session_journal as journal;
pub use omnigent_core::workflows::graph::{StepEdge, StepNode, StepsLayout};
pub use omnigent_core::workflows::proposal::{DescriptionEdit, DescriptionWrite, SourcePosition};
pub use omnigent_core::workflows::runs::{PlanRunControl, RunState, RunStateKind};
use omnigent_core::workflows::{self as core, graph, proposal, runs};
pub use omnigent_core::workflows::{
    RunProgress, RunSessionStatus, RunStarter, SavedWorkflow, SavedWorkflowRun, WorkflowPage,
};

use crate::automations::AutomationGrant;
use crate::client::ClientCore;
use crate::errors::CoreError;
use crate::session_journal::{GraphRevision, JournalEntry, PlanStep, StepState, TaskAction};

/// A saved workflow with its steps.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct WorkflowDetail {
    /// What a list shows of it.
    pub workflow: SavedWorkflow,
    /// The saved plan; empty for a draft.
    pub steps: Vec<PlanStep>,
    /// The conversation where its owner revises the plan.
    pub planning_session_id: Option<String>,
    /// The planning chat's proposal the description was saved from or kept over.
    pub description_source: Option<String>,
}

impl From<core::WorkflowDetail> for WorkflowDetail {
    fn from(detail: core::WorkflowDetail) -> Self {
        Self {
            workflow: detail.workflow,
            steps: detail.steps,
            planning_session_id: detail.planning_session_id,
            description_source: detail.description_source,
        }
    }
}

impl From<WorkflowDetail> for core::WorkflowDetail {
    fn from(detail: WorkflowDetail) -> Self {
        Self {
            workflow: detail.workflow,
            steps: detail.steps,
            planning_session_id: detail.planning_session_id,
            description_source: detail.description_source,
        }
    }
}

/// One run of a saved workflow: a session that started it.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
#[allow(
    clippy::struct_excessive_bools,
    reason = "independent facts of the server's record, mirrored one to one"
)]
#[allow(
    clippy::use_self,
    reason = "UniFFI names the nested runs' record type from the field as written"
)]
pub struct WorkflowRun {
    /// The id of the plan entry that started the run.
    pub id: String,
    /// The saved workflow it follows; empty when the server didn't say.
    pub workflow_id: String,
    /// The graph's id or legacy position.
    pub plan_graph_revision: Option<GraphRevision>,
    /// The run's session.
    pub session_id: String,
    /// The session's title; empty when it has none yet.
    pub title: String,
    /// When the run's plan was written, in epoch seconds.
    pub started_at: i64,
    /// The session's current run, which can take actions.
    pub is_current: bool,
    /// The session's status.
    pub session_status: RunSessionStatus,
    /// Work outlives the session's turn.
    pub background_work_running: bool,
    /// The session's sandbox is still launching.
    pub sandbox_launching: bool,
    /// The session is archived.
    pub archived: bool,
    /// The steps, counted by their current status.
    pub progress: RunProgress,
    /// The latest plan's steps within this invocation.
    pub steps: Vec<PlanStep>,
    /// Each of those steps' newest status entry.
    pub statuses: Vec<JournalEntry>,
    /// Its workflow's name when the workflow is the caller's.
    pub workflow_name: Option<String>,
    /// The session that started it, when another session did.
    pub started_by: Option<RunStarter>,
    /// The first page of the workflow runs below this one.
    pub descendant_runs: Vec<WorkflowRun>,
    /// How many workflow runs are below this one, on every page.
    pub descendant_run_count: u32,
    /// Continues `descendant_runs`; `nil` when they are all here.
    pub descendant_runs_cursor: Option<String>,
    /// Some run below this one is working or waiting for input.
    pub descendant_runs_active: bool,
}

impl From<core::WorkflowRun> for WorkflowRun {
    fn from(run: core::WorkflowRun) -> Self {
        Self {
            id: run.id,
            workflow_id: run.workflow_id,
            plan_graph_revision: run.plan_graph_revision.map(Into::into),
            session_id: run.session_id,
            title: run.title,
            started_at: run.started_at,
            is_current: run.is_current,
            session_status: run.session_status,
            background_work_running: run.background_work_running,
            sandbox_launching: run.sandbox_launching,
            archived: run.archived,
            progress: run.progress,
            steps: run.steps,
            statuses: run.statuses.into_iter().map(Into::into).collect(),
            workflow_name: run.workflow_name,
            started_by: run.started_by,
            descendant_runs: run.descendant_runs.into_iter().map(Into::into).collect(),
            descendant_run_count: run.descendant_run_count,
            descendant_runs_cursor: run.descendant_runs_cursor,
            descendant_runs_active: run.descendant_runs_active,
        }
    }
}

impl From<WorkflowRun> for core::WorkflowRun {
    fn from(run: WorkflowRun) -> Self {
        Self {
            id: run.id,
            workflow_id: run.workflow_id,
            plan_graph_revision: run.plan_graph_revision.map(Into::into),
            session_id: run.session_id,
            title: run.title,
            started_at: run.started_at,
            is_current: run.is_current,
            session_status: run.session_status,
            background_work_running: run.background_work_running,
            sandbox_launching: run.sandbox_launching,
            archived: run.archived,
            progress: run.progress,
            steps: run.steps,
            statuses: run.statuses.into_iter().map(Into::into).collect(),
            workflow_name: run.workflow_name,
            started_by: run.started_by,
            descendant_runs: run.descendant_runs.into_iter().map(Into::into).collect(),
            descendant_run_count: run.descendant_run_count,
            descendant_runs_cursor: run.descendant_runs_cursor,
            descendant_runs_active: run.descendant_runs_active,
        }
    }
}

/// One page of runs.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct WorkflowRunPage {
    /// The page's runs, newest first.
    pub runs: Vec<WorkflowRun>,
    /// The cursor for the next page; `nil` on the last.
    pub next_cursor: Option<String>,
}

impl From<core::WorkflowRunPage> for WorkflowRunPage {
    fn from(page: core::WorkflowRunPage) -> Self {
        Self {
            runs: page.runs.into_iter().map(Into::into).collect(),
            next_cursor: page.next_cursor,
        }
    }
}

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

/// The planning chat's latest proposal for a workflow.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct PlanProposal {
    /// The plan entry.
    pub entry_id: String,
    /// Its steps.
    pub steps: Vec<PlanStep>,
    /// Its description, when newer than the one the workflow's came from.
    pub proposed_description: Option<String>,
    /// A different description Save plan offers to apply.
    pub new_description: Option<String>,
    /// Save plan changes the workflow.
    pub has_changes: bool,
}

impl From<proposal::PlanProposal> for PlanProposal {
    fn from(proposal: proposal::PlanProposal) -> Self {
        Self {
            entry_id: proposal.entry_id,
            steps: proposal.steps,
            proposed_description: proposal.proposed_description,
            new_description: proposal.new_description,
            has_changes: proposal.has_changes,
        }
    }
}

impl From<PlanProposal> for proposal::PlanProposal {
    fn from(proposal: PlanProposal) -> Self {
        Self {
            entry_id: proposal.entry_id,
            steps: proposal.steps,
            proposed_description: proposal.proposed_description,
            new_description: proposal.new_description,
            has_changes: proposal.has_changes,
        }
    }
}

fn core_entries(entries: Vec<JournalEntry>) -> Vec<journal::JournalEntry> {
    entries.into_iter().map(Into::into).collect()
}

/// The planning chat's first message for `workflow`.
#[uniffi::export]
#[must_use]
pub fn edit_workflow_plan_prompt(workflow: WorkflowDetail) -> String {
    core::edit_workflow_plan_prompt(&workflow.into())
}

/// The session's turn, delegated work, background work, or its sandbox launch.
#[uniffi::export]
#[must_use]
pub fn is_workflow_run_working(run: WorkflowRun) -> bool {
    runs::is_run_working(&run.into())
}

/// Where a run stands, for its row.
#[uniffi::export]
#[must_use]
pub fn describe_workflow_run(run: WorkflowRun, session_working: bool) -> RunState {
    runs::describe_run(&run.into(), session_working)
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
    runs::run_step_actions(&run.into(), session_working, stopping, owned)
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

/// The run button a run's row shows; `nil` for none.
#[uniffi::export]
#[must_use]
pub fn workflow_run_control(
    run: WorkflowRun,
    session_working: bool,
    stopping: bool,
    owned: bool,
) -> Option<PlanRunControl> {
    runs::run_control(&run.into(), session_working, stopping, owned)
}

/// The session a run names under "Started by"; none below the session that started it.
#[uniffi::export]
#[must_use]
pub fn workflow_run_starter_shown(
    run: WorkflowRun,
    parent_session_id: Option<String>,
) -> Option<RunStarter> {
    runs::run_starter_shown(&run.into(), parent_session_id.as_deref())
}

/// A run's descendants from its first page and later pages, each run once.
#[uniffi::export]
#[must_use]
pub fn merge_descendant_runs(run: WorkflowRun, more: Vec<WorkflowRun>) -> Vec<WorkflowRun> {
    let more: Vec<core::WorkflowRun> = more.into_iter().map(Into::into).collect();
    runs::merge_descendant_runs(&run.into(), &more)
        .into_iter()
        .map(Into::into)
        .collect()
}

/// Whether "Ran N workflows" starts open.
#[uniffi::export]
#[must_use]
pub fn descendant_runs_active(run: WorkflowRun, descendants: Vec<WorkflowRun>) -> bool {
    let descendants: Vec<core::WorkflowRun> = descendants.into_iter().map(Into::into).collect();
    runs::descendants_active(&run.into(), &descendants)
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
    let entries = core_entries(entries);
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
    let entries = core_entries(entries);
    journal::current_plan(&entries)
        .map(|plan| plan.steps.clone())
        .unwrap_or_default()
}

/// The planning chat's current proposal for `workflow`; `nil` without one.
#[uniffi::export]
#[must_use]
pub fn workflow_plan_proposal(
    workflow: WorkflowDetail,
    entries: Vec<JournalEntry>,
    source_position: SourcePosition,
) -> Option<PlanProposal> {
    proposal::plan_proposal(&workflow.into(), &core_entries(entries), source_position)
        .map(Into::into)
}

/// The entry to place with [`SourcePosition`], when the read journal doesn't hold it.
#[uniffi::export]
#[must_use]
pub fn description_source_to_place(
    workflow: WorkflowDetail,
    entries: Vec<JournalEntry>,
) -> Option<String> {
    proposal::description_source_to_place(&workflow.into(), &core_entries(entries))
}

/// What Save plan writes with the proposal's description; `nil` when it offers none.
#[uniffi::export]
#[must_use]
pub fn plan_save_description(
    workflow: WorkflowDetail,
    proposal: PlanProposal,
    use_proposed: bool,
) -> Option<DescriptionWrite> {
    proposal::plan_save_description(&workflow.into(), &proposal.into(), use_proposed)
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

/// Markdown as one plain line, for a step's preview in its graph box.
#[uniffi::export]
#[must_use]
pub fn markdown_preview_text(markdown: String) -> String {
    omnigent_core::markdown_preview::markdown_preview_text(&markdown)
}

/// The steps laid out as a graph.
#[uniffi::export]
#[must_use]
pub fn layout_workflow_steps(steps: Vec<PlanStep>) -> StepsLayout {
    graph::layout_steps(&steps)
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
        self.sessions()
            .workflow(&id)
            .await
            .map(Into::into)
            .map_err(CoreError::from)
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
            .map(Into::into)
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
            .map(Into::into)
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
            .map(Into::into)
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
            .map(Into::into)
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
            .map(Into::into)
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
            .map(Into::into)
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
            .map(Into::into)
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
