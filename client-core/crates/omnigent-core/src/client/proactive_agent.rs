//! Omni Advisor, the server's proactive agent (`/v1/proactive-agent`).

use std::collections::BTreeSet;

use serde_json::{Value, json};

use super::json::{as_object, opt_bool_or, opt_objects, opt_str, opt_str_non_empty, req_str};
use super::{ClientCore, SessionError};
use crate::http::HttpTransport;
use crate::macros::{pub_enums, pub_structs};

const SETTINGS_PATH: &str = "/v1/proactive-agent/settings";
const PROMPT_PATH: &str = "/v1/proactive-agent/prompt";
const RUNS_PATH: &str = "/v1/proactive-agent/runs";

/// The advisor's name wherever it shows.
pub const ADVISOR_NAME: &str = "Omni Advisor";

pub_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum), uniffi(name = "AdvisorScopeRecord"))] pub enum AdvisorScope => "Whose switch a change flips." {
        Me => "The caller's own (`…/settings/me`); any user may change it.",
        Workspace => "Everyone's (`…/settings/workspace`); admins, or a single-user owner.",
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
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[allow(clippy::struct_excessive_bools, reason = "the server's settings, mirrored one to one")] pub struct AdvisorSettings => "Whether the advisor runs for the caller, and who may change that." {
        pub workspace_enabled: bool => "The workspace lets it run.",
        pub user_enabled: bool => "The caller has it on.",
        pub enabled: bool => "It runs for the caller: both of the above.",
        pub can_manage_workspace: bool => "The caller may change the workspace switch.",
        pub agent_id: Option<String> => "The agent whose Inbox items are the advisor's.",
    }
}

impl AdvisorSettings {
    /// Decodes a settings answer.
    /// # Errors
    /// A description of the first field with the wrong shape.
    pub fn from_value(value: &Value) -> Result<Self, String> {
        let object = as_object(value, SETTINGS_PATH)?;
        let workspace_enabled = opt_bool_or(object, "workspace_enabled", true)?;
        let user_enabled = opt_bool_or(object, "user_enabled", true)?;
        Ok(Self {
            workspace_enabled,
            user_enabled,
            enabled: opt_bool_or(object, "enabled", workspace_enabled && user_enabled)?,
            can_manage_workspace: opt_bool_or(object, "can_manage_workspace", true)?,
            agent_id: opt_str_non_empty(object, "agent_id")?,
        })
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
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record), uniffi(name = "AdvisorPromptRecord"))] pub struct AdvisorPrompt => "The advisor's instructions for every user (admins)." {
        pub prompt: String => "The prompt in use: the override, else the built-in one.",
        pub default_prompt: String => "The built-in prompt.",
        pub overridden: bool => "An admin replaced the built-in prompt.",
    }
}

impl AdvisorPrompt {
    /// Decodes a prompt answer.
    /// # Errors
    /// A description of the first field with the wrong shape.
    pub fn from_value(value: &Value) -> Result<Self, String> {
        let object = as_object(value, PROMPT_PATH)?;
        Ok(Self {
            prompt: req_str(object, "prompt")?,
            default_prompt: opt_str(object, "default_prompt")?.unwrap_or_default(),
            overridden: opt_bool_or(object, "overridden", false)?,
        })
    }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] pub struct AdvisorRunStarted => "A run Run now started." {
        pub user_id: String => "For whom.",
        pub task_id: String => "Their advisor task.",
        pub run_id: Option<String> => "The run, when the scheduler reported it.",
    }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] pub struct AdvisorRunSkipped => "A user Run now started nothing for, and why (`no_task`, `turned_off`, `already_running`, `unavailable`, or a newer reason as sent)." {
        pub user_id: String => "For whom.",
        pub reason: String => "The server's reason code.",
    }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] pub struct AdvisorRuns => "What Run now did." {
        pub started: Vec<AdvisorRunStarted> => "Runs started.",
        pub skipped: Vec<AdvisorRunSkipped> => "Users skipped.",
        pub truncated: bool => "`*` matched more tasks than one request starts.",
    }
}

impl AdvisorRuns {
    /// Decodes a Run now answer.
    /// # Errors
    /// A description of the first field with the wrong shape.
    pub fn from_value(value: &Value) -> Result<Self, String> {
        let object = as_object(value, RUNS_PATH)?;
        let started = opt_objects(object, "started")?
            .into_iter()
            .map(|row| {
                Ok(AdvisorRunStarted {
                    user_id: req_str(row, "user_id")?,
                    task_id: req_str(row, "task_id")?,
                    run_id: opt_str(row, "run_id")?,
                })
            })
            .collect::<Result<_, String>>()?;
        let skipped = opt_objects(object, "skipped")?
            .into_iter()
            .map(|row| {
                Ok(AdvisorRunSkipped {
                    user_id: req_str(row, "user_id")?,
                    reason: req_str(row, "reason")?,
                })
            })
            .collect::<Result<_, String>>()?;
        Ok(Self {
            started,
            skipped,
            truncated: opt_bool_or(object, "truncated", false)?,
        })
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
    /// # Errors
    /// The read errors (`404` where the server doesn't offer it); [`SessionError::MalformedResponse`].
    pub async fn advisor_settings(&self) -> Result<AdvisorSettings, SessionError> {
        self.get_decoded(SETTINGS_PATH, &[], AdvisorSettings::from_value)
            .await
    }

    /// Turns the advisor on or off for the caller or, for an admin, the workspace.
    /// # Errors
    /// `Forbidden` (403) when the caller may not change the workspace; the write errors; `DeliveryUncertain` for an unreadable acknowledgement.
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
    /// # Errors
    /// `Forbidden` for a non-admin; the read errors; [`SessionError::MalformedResponse`].
    pub async fn advisor_prompt(&self) -> Result<AdvisorPrompt, SessionError> {
        self.get_decoded(PROMPT_PATH, &[], AdvisorPrompt::from_value)
            .await
    }

    /// Replaces the advisor's prompt for every user; `None` or blank restores the built-in one.
    /// # Errors
    /// `Rejected` (400) for a prompt over the server's limit; `Forbidden` for a non-admin; the write errors; `DeliveryUncertain` for an unreadable acknowledgement.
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
    /// # Errors
    /// `Rejected` (400) for an empty list, too many users or `*` among others; `Forbidden` for a non-admin; the write errors; `DeliveryUncertain` for an unreadable acknowledgement.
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
