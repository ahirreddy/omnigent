//! Omni Advisor, the server's proactive agent (`/v1/proactive-agent`).

use std::collections::BTreeSet;

use serde_json::{Value, json};

use super::json::Obj;

const SETTINGS_PATH: &str = "/v1/proactive-agent/settings";
const PROMPT_PATH: &str = "/v1/proactive-agent/prompt";
const RUNS_PATH: &str = "/v1/proactive-agent/runs";
pub const ADVISOR_NAME: &str = "Omni Advisor";

client_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
    #[cfg_attr(feature = "uniffi", derive(uniffi::Enum), uniffi(name = "AdvisorScopeRecord"))]
    pub enum AdvisorScope { Me, Workspace }
}
client_records! {
    pub struct AdvisorSettings {
        workspace_enabled: bool, user_enabled: bool, enabled: bool, can_manage_workspace: bool, agent_id: Option<String>,
    }
    uniffi("AdvisorPromptRecord") pub struct AdvisorPrompt { prompt: String, default_prompt: String, overridden: bool }
    pub struct AdvisorRunStarted { user_id: String, task_id: String, run_id: Option<String> }
    pub struct AdvisorRunSkipped { user_id: String, reason: String }
    pub struct AdvisorRuns { started: Vec<AdvisorRunStarted>, skipped: Vec<AdvisorRunSkipped>, truncated: bool }
}
impl_fns! {
    AdvisorScope {
        const fn path(self) -> &'static str => match self {
            Self::Me => "/v1/proactive-agent/settings/me", Self::Workspace => "/v1/proactive-agent/settings/workspace",
        };
    }
    AdvisorSettings {
        pub fn from_value(value: &Value) -> Result<Self, String> => {
            let obj = Obj::of(value, SETTINGS_PATH)?;
            let (workspace_enabled, user_enabled) = (obj.bool_or("workspace_enabled", true)?, obj.bool_or("user_enabled", true)?);
            decode_obj! { obj => Self {
                = workspace_enabled, = user_enabled, enabled: bool_or("enabled", workspace_enabled && user_enabled),
                can_manage_workspace: bool_or("can_manage_workspace", true), agent_id: non_empty,
            }}
        };
        #[must_use] pub const fn shows_on(&self) -> bool => self.user_enabled && self.workspace_enabled;
        #[must_use] pub fn posted(&self, agent_id: &str) -> bool => self.agent_id.as_deref() == Some(agent_id);
    }
    AdvisorPrompt {
        pub fn from_value(value: &Value) -> Result<Self, String> => {
            let obj = Obj::of(value, PROMPT_PATH)?;
            decode_obj! { obj => Self { prompt: req_str, default_prompt: str_or, overridden: bool } }
        };
    }
    AdvisorRuns {
        pub fn from_value(value: &Value) -> Result<Self, String> => {
            let obj = Obj::of(value, RUNS_PATH)?;
            decode_obj! { obj => Self {
                started: map_objs("started", |r| decode_obj! { r => AdvisorRunStarted { user_id: req_str, task_id: req_str, run_id: str } }),
                skipped: map_objs("skipped", |r| decode_obj! { r => AdvisorRunSkipped { user_id: req_str, reason: req_str } }),
                truncated: bool,
            }}
        };
        #[must_use] pub fn summary(&self) -> String => {
            let count = self.started.len();
            let started = format!("Started {count} {}{}.", if count == 1 { "run" } else { "runs" }, if self.truncated { ", the most one request starts" } else { "" });
            if self.skipped.is_empty() { return started; }
            let skipped: Vec<String> = self.skipped.iter().map(|s| format!("{} ({})", s.user_id, skip_reason(&s.reason))).collect();
            format!("{started} Skipped: {}.", skipped.join(", "))
        };
    }
}
fns! {
    #[must_use] pub fn skip_reason(reason: &str) -> &str => match reason {
        "no_task" => "no task yet", "turned_off" => "turned off",
        "already_running" => "already running", "unavailable" => "scheduler unavailable", other => other,
    };
    #[must_use] #[cfg_attr(feature = "uniffi", uniffi::export(name = "advisor_run_users"))]
    pub fn parse_run_users(text: &str) -> Vec<String> => {
        let mut seen = BTreeSet::new();
        text.split(|c: char| c == ',' || c.is_whitespace())
            .filter(|u| !u.is_empty() && seen.insert(*u)).map(str::to_owned).collect()
    };
}
client_methods! {
    pub get advisor_settings(&self) -> AdvisorSettings => (SETTINGS_PATH, &[], AdvisorSettings::from_value);
    pub write_ack set_advisor_enabled(&self, scope: AdvisorScope, enabled: bool) -> AdvisorSettings =>
        ("PUT", scope.path(), &json!({ "enabled": enabled }), AdvisorSettings::from_value);
    pub get advisor_prompt(&self) -> AdvisorPrompt => (PROMPT_PATH, &[], AdvisorPrompt::from_value);
    pub write_ack save_advisor_prompt(&self, prompt: Option<&str>) -> AdvisorPrompt =>
        ("PUT", PROMPT_PATH, &json!({ "prompt": prompt.filter(|t| !t.trim().is_empty()) }), AdvisorPrompt::from_value);
    pub write_ack run_advisor(&self, users: &[String]) -> AdvisorRuns =>
        ("POST", RUNS_PATH, &json!({ "users": users }), AdvisorRuns::from_value);
}

#[cfg(test)]
#[path = "proactive_agent_tests.rs"]
mod tests;
