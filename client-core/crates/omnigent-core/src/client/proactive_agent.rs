//! Omni Advisor, the server's proactive agent (`/v1/proactive-agent`).

use std::collections::BTreeSet;

use serde_json::{Value, json};

use super::json::Obj;
use super::{ClientCore, SessionError};
use crate::http::HttpTransport;
use crate::macros::pub_structs;

const SETTINGS_PATH: &str = "/v1/proactive-agent/settings";
const PROMPT_PATH: &str = "/v1/proactive-agent/prompt";
const RUNS_PATH: &str = "/v1/proactive-agent/runs";

/// The advisor's name wherever it shows.
pub const ADVISOR_NAME: &str = "Omni Advisor";

client_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum), uniffi(name = "AdvisorScopeRecord"))] pub enum AdvisorScope => "Whose advisor switch a change flips." {
        Me, Workspace,
    }
}

impl AdvisorScope {
    const fn path(self) -> &'static str {
        match self {
            Self::Me => "/v1/proactive-agent/settings/me",
            Self::Workspace => "/v1/proactive-agent/settings/workspace",
        }
    }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] pub struct AdvisorSettings => "Whether the advisor runs for the caller and who may change it." {
        pub workspace_enabled: bool, pub user_enabled: bool, pub enabled: bool,
        pub can_manage_workspace: bool, pub agent_id: Option<String>,
    }
}

impl AdvisorSettings {
    /// Decodes a settings answer.
    pub fn from_value(value: &Value) -> Result<Self, String> {
        let obj = Obj::of(value, SETTINGS_PATH)?;
        let workspace_enabled = obj.bool_or("workspace_enabled", true)?;
        let user_enabled = obj.bool_or("user_enabled", true)?;
        decode_obj! { obj => Self {
            = workspace_enabled, = user_enabled,
            enabled: bool_or("enabled", workspace_enabled && user_enabled),
            can_manage_workspace: bool_or("can_manage_workspace", true), agent_id: non_empty,
        }}
    }

    /// The caller's switch reads on only while the workspace lets it run, as on the web.
    #[must_use]
    pub const fn shows_on(&self) -> bool {
        self.user_enabled && self.workspace_enabled
    }

    /// Whether an Inbox item from `agent_id` is the advisor's.
    #[must_use]
    pub fn posted(&self, agent_id: &str) -> bool {
        self.agent_id.as_deref() == Some(agent_id)
    }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record), uniffi(name = "AdvisorPromptRecord"))] pub struct AdvisorPrompt => "Advisor instructions for every user." {
        pub prompt: String, pub default_prompt: String, pub overridden: bool,
    }
}

impl AdvisorPrompt {
    /// Decodes a prompt answer.
    pub fn from_value(value: &Value) -> Result<Self, String> {
        let obj = Obj::of(value, PROMPT_PATH)?;
        decode_obj! { obj => Self { prompt: req_str, default_prompt: str_or, overridden: bool } }
    }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] pub struct AdvisorRunStarted => "A run started by Run now." {
        pub user_id: String, pub task_id: String, pub run_id: Option<String>,
    }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] pub struct AdvisorRunSkipped => "A user skipped by Run now." {
        pub user_id: String, pub reason: String,
    }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] pub struct AdvisorRuns => "Outcome of Run now." {
        pub started: Vec<AdvisorRunStarted>, pub skipped: Vec<AdvisorRunSkipped>, pub truncated: bool,
    }
}

impl AdvisorRuns {
    /// Decodes a Run now answer.
    pub fn from_value(value: &Value) -> Result<Self, String> {
        let obj = Obj::of(value, RUNS_PATH)?;
        decode_obj! { obj => Self {
            started: map_objs("started", |r| decode_obj! { r => AdvisorRunStarted { user_id: req_str, task_id: req_str, run_id: str } }),
            skipped: map_objs("skipped", |r| decode_obj! { r => AdvisorRunSkipped { user_id: req_str, reason: req_str } }),
            truncated: bool,
        }}
    }

    /// The web's result line: "Started 2 runs.
    #[must_use]
    pub fn summary(&self) -> String {
        let count = self.started.len();
        let noun = if count == 1 { "run" } else { "runs" };
        let cap = if self.truncated {
            ", the most one request starts"
        } else {
            ""
        };
        let started = format!("Started {count} {noun}{cap}.");
        if self.skipped.is_empty() {
            return started;
        }
        let skipped: Vec<String> = self
            .skipped
            .iter()
            .map(|skip| format!("{} ({})", skip.user_id, skip_reason(&skip.reason)))
            .collect();
        format!("{started} Skipped: {}.", skipped.join(", "))
    }
}

/// The web's words for a skip reason; a newer code shows as sent.
#[must_use]
pub fn skip_reason(reason: &str) -> &str {
    match reason {
        "no_task" => "no task yet",
        "turned_off" => "turned off",
        "already_running" => "already running",
        "unavailable" => "scheduler unavailable",
        other => other,
    }
}

/// The Run now field's users: split on commas and white space, each once, in order.
#[must_use]
#[cfg_attr(feature = "uniffi", uniffi::export(name = "advisor_run_users"))]
pub fn parse_run_users(text: &str) -> Vec<String> {
    let mut seen = BTreeSet::new();
    text.split(|character: char| character == ',' || character.is_whitespace())
        .filter(|user| !user.is_empty() && seen.insert(*user))
        .map(str::to_owned)
        .collect()
}

impl<T: HttpTransport> ClientCore<T> {
    /// The caller's advisor settings (`GET /v1/proactive-agent/settings`).
    pub async fn advisor_settings(&self) -> Result<AdvisorSettings, SessionError> {
        self.get_decoded(SETTINGS_PATH, &[], AdvisorSettings::from_value)
            .await
    }

    /// Turns the advisor on or off for the caller or, for an admin, the workspace.
    pub async fn set_advisor_enabled(
        &self,
        scope: AdvisorScope,
        enabled: bool,
    ) -> Result<AdvisorSettings, SessionError> {
        self.write_acked(
            "PUT",
            scope.path(),
            &json!({ "enabled": enabled }),
            AdvisorSettings::from_value,
        )
        .await
    }

    /// The advisor's prompt (admins; `GET /v1/proactive-agent/prompt`).
    pub async fn advisor_prompt(&self) -> Result<AdvisorPrompt, SessionError> {
        self.get_decoded(PROMPT_PATH, &[], AdvisorPrompt::from_value)
            .await
    }

    /// Replaces the advisor's prompt for every user; `None` or blank restores the built-in one.
    pub async fn save_advisor_prompt(
        &self,
        prompt: Option<&str>,
    ) -> Result<AdvisorPrompt, SessionError> {
        let prompt = prompt.filter(|text| !text.trim().is_empty());
        self.write_acked(
            "PUT",
            PROMPT_PATH,
            &json!({ "prompt": prompt }),
            AdvisorPrompt::from_value,
        )
        .await
    }

    /// Starts advisor runs now for `users` (see [`parse_run_users`]; `["*"]` is everyone).
    pub async fn run_advisor(&self, users: &[String]) -> Result<AdvisorRuns, SessionError> {
        self.write_acked(
            "POST",
            RUNS_PATH,
            &json!({ "users": users }),
            AdvisorRuns::from_value,
        )
        .await
    }
}

#[cfg(test)]
#[path = "proactive_agent_tests.rs"]
mod tests;
