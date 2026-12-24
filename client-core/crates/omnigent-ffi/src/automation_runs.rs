//! The plans an automation's runs follow, for the run history's tasks, status line, plan
//! control and graph. Records mirror `omnigent_core::workflows::automation_runs`.

use omnigent_core::workflows::automation_runs as core;
pub use omnigent_core::workflows::automation_runs::AutomationRunSteps;

use crate::client::ClientCore;
use crate::errors::CoreError;
use crate::session_journal::StepStatus;
use crate::workflows::WorkflowRun;

/// What a run's agent last wrote about its work.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct RunStatusText {
    /// The status it wrote.
    pub status: StepStatus,
    /// The status's label: "Done", "Waiting for you".
    pub label: String,
    /// Its words, e.g. "Opened 2 PRs".
    pub text: String,
}

/// The newest status words a run's agent wrote; `nil` when none gave any.
#[uniffi::export]
#[must_use]
pub fn automation_run_status_text(steps: AutomationRunSteps) -> Option<RunStatusText> {
    core::latest_status_text(&steps.statuses).map(|found| RunStatusText {
        status: found.status,
        label: found.status.label().to_owned(),
        text: found.text,
    })
}

/// Whether the run stops, continues or acts on its tasks: its session's current plan, with a
/// known plan entry.
#[uniffi::export]
#[must_use]
pub fn automation_run_takes_actions(steps: AutomationRunSteps) -> bool {
    steps.takes_actions()
}

/// The run as a workflow run of `session_id`, for its strip, graph and plan control.
#[uniffi::export]
#[must_use]
pub fn automation_run_workflow_run(
    steps: AutomationRunSteps,
    session_id: String,
    started_at: i64,
    session_working: bool,
) -> WorkflowRun {
    steps.as_workflow_run(&session_id, started_at, session_working)
}

#[uniffi::export]
impl ClientCore {
    /// The plans the newest runs of automation `id` follow; a viewer gets none.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: `InvalidIdentifier`; the read errors and `MalformedResponse`.
    pub async fn automation_run_steps(
        &self,
        id: String,
    ) -> Result<Vec<AutomationRunSteps>, CoreError> {
        self.sessions()
            .automation_run_steps(&id)
            .await
            .map_err(CoreError::from)
    }
}
