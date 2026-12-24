//! Omni Advisor: the caller's and the workspace's switches, the admin's prompt and Run now. The
//! rules are `omnigent_core::proactive_agent`.

use omnigent_core::proactive_agent::{self as core, AdvisorRuns, AdvisorSettings};
pub use omnigent_core::proactive_agent::{
    AdvisorPrompt as AdvisorPromptRecord, AdvisorScope as AdvisorScopeRecord,
};

use crate::client::ClientCore;
use crate::macros::{map_struct, session_methods};

/// Whether the advisor runs for the caller, and who may change that.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct AdvisorSettingsRecord {
    /// The workspace lets it run.
    pub workspace_enabled: bool,
    /// The caller has it on.
    pub user_enabled: bool,
    /// It runs for the caller.
    pub enabled: bool,
    /// The caller may change the workspace switch.
    pub can_manage_workspace: bool,
    /// The agent whose Inbox items are the advisor's.
    pub agent_id: Option<String>,
    /// The caller's switch reads on: theirs and the workspace's are both on.
    pub shows_on: bool,
}

impl From<AdvisorSettings> for AdvisorSettingsRecord {
    fn from(settings: AdvisorSettings) -> Self {
        let shows_on = settings.shows_on();
        map_struct!(settings => Self {
            same: [workspace_enabled, user_enabled, enabled, can_manage_workspace, agent_id],
            set: { shows_on: shows_on },
        })
    }
}

/// What Run now did.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct AdvisorRunsRecord {
    /// Runs started.
    pub started: u32,
    /// The web's result line.
    pub summary: String,
}

impl From<AdvisorRuns> for AdvisorRunsRecord {
    fn from(runs: AdvisorRuns) -> Self {
        Self {
            started: u32::try_from(runs.started.len()).unwrap_or(u32::MAX),
            summary: runs.summary(),
        }
    }
}

/// The advisor's name wherever it shows.
#[must_use]
#[uniffi::export]
pub fn advisor_name() -> String {
    core::ADVISOR_NAME.to_owned()
}

session_methods! {
    /// The caller's advisor settings.
    async fn advisor_settings() -> AdvisorSettingsRecord
        => into |s| s.advisor_settings();
    /// Turns the advisor on or off for the caller or the workspace.
    async fn set_advisor_enabled(
        scope: AdvisorScopeRecord,
        enabled: bool,
    ) -> AdvisorSettingsRecord
        => into |s| s.set_advisor_enabled(scope, enabled);
    /// The advisor's prompt (admins).
    async fn advisor_prompt() -> AdvisorPromptRecord
        => |s| s.advisor_prompt();
    /// Replaces the advisor's prompt; `nil` or blank restores the built-in one.
    async fn save_advisor_prompt(prompt: Option<String>) -> AdvisorPromptRecord
        => |s| s.save_advisor_prompt(prompt.as_deref());
    /// Starts advisor runs now for `users` (`["*"]` is everyone with it on).
    async fn run_advisor(users: Vec<String>) -> AdvisorRunsRecord
        => into |s| s.run_advisor(&users);
}
