//! Session list rows, snapshots, and pages.

use std::collections::BTreeMap;

use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};

use crate::content::{self, ContentPart};
use crate::elicitation::ElicitationRequest;
use crate::error::{DecodeError, FromWire, decode_as};
use crate::field::null_as_default;
use crate::items::ConversationItem;
use crate::page::Page;
use crate::wire_enum::{eq_structs, pub_structs, wire_enum, wire_structs};

wire_enum! {
    pub enum SessionStatus {
        Idle = "idle", Launching = "launching", Running = "running",
        Waiting = "waiting", Failed = "failed",
    }
    pub enum SandboxStage {
        Provisioning = "provisioning", ActionRequired = "action_required", Cloning = "cloning",
        Starting = "starting", Connecting = "connecting", Ready = "ready", Failed = "failed",
    }
    pub enum McpStartupStatus {
        Starting = "starting", Ready = "ready", Failed = "failed", Cancelled = "cancelled",
    }
}

impl SessionStatus {
    #[must_use]
    pub const fn is_busy(&self) -> bool {
        matches!(self, Self::Launching | Self::Running | Self::Waiting)
    }
}

eq_structs! {
    pub struct NativeReasoningEffort { tri value: String }
    pub struct ErrorDetail {
        req { code: String, message: String },
        opt { title: String, cause: String, remediation: String, undelivered: bool },
    }
    #[derive(Default)]
    pub struct BackgroundTaskInfo {
        opt id: String,
        #[serde(default, rename = "type", skip_serializing_if = "Option::is_none")] task_type: Option<String>,
        opt { status: String, description: String, command: String },
    }
    pub struct SandboxStatus {
        req stage: SandboxStage, opt { error: String, provider: String, details: String },
    }
    pub struct McpServerStartup { req status: McpStartupStatus, opt error: String }
    pub struct ReasoningEffortOption {
        #[serde(rename = "reasoningEffort")] reasoning_effort: String,
        opt description: String,
    }
    pub struct NativeModelOption {
        req id: String, opt model: String,
        #[serde(default, rename = "displayName", skip_serializing_if = "Option::is_none")] display_name: Option<String>,
        #[serde(default, rename = "defaultReasoningEffort", skip_serializing_if = "Option::is_none")] default_reasoning_effort: Option<String>,
        #[serde(default, rename = "supportedReasoningEfforts", deserialize_with = "null_as_default")] supported_reasoning_efforts: Vec<ReasoningEffortOption>,
        #[serde(default, rename = "isDefault", skip_serializing_if = "Option::is_none")] is_default: Option<bool>,
        opt hidden: bool,
        #[serde(flatten)] extra: Map<String, Value>,
    }
    pub struct PendingInput {
        req pending_id: String,
        #[serde(deserialize_with = "content::content_parts")] content: Vec<ContentPart>,
        opt created_by: String,
    }
    pub struct FailedInput {
        #[serde(flatten)] input: PendingInput,
        #[serde(default)] delivery_outcome: StartupDelivery,
        opt { preceding_item_ids: Vec<String>, following_item_ids: Vec<String> },
    }
}

wire_structs! {
    #[derive(Default)]
    pub struct ModelUsage {
        opt {
            input_tokens: u64, output_tokens: u64, total_tokens: u64,
            cache_read_input_tokens: u64, cache_creation_input_tokens: u64, total_cost_usd: f64,
        },
    }
    pub struct PullRequestSummary {
        req { url: String, provider: String, repository: String, number: u64 },
        opt { title: String, state: String },
        def is_draft: bool,
        opt { provider_display: BTreeMap<String, String>, state_checked_at: f64 },
    }
}

impl SandboxStatus {
    #[must_use]
    pub const fn is_launching(&self) -> bool {
        !matches!(self.stage, SandboxStage::Ready | SandboxStage::Failed)
    }
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
#[serde(rename_all = "snake_case")]
pub enum StartupDelivery {
    NotDelivered,
    #[default]
    #[serde(other)]
    Unconfirmed,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub struct SessionPermissions {
    pub level: Option<i64>,
}

impl SessionPermissions {
    #[must_use]
    pub const fn is_read_only(self) -> bool {
        !self.can_rename()
    }
    #[must_use]
    pub const fn can_pin(self) -> bool {
        matches!(self.level, Some(level) if level >= 1)
    }
    #[must_use]
    pub const fn can_rename(self) -> bool {
        matches!(self.level, Some(level) if level >= 2)
    }
    #[must_use]
    pub const fn can_archive(self) -> bool {
        matches!(self.level, Some(level) if level >= 4)
    }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
    #[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
    pub struct SessionFamily {
        id: String,
        #[serde(default, skip_serializing_if = "Option::is_none")] representative_id: Option<String>,
        #[serde(default, skip_serializing_if = "Option::is_none")] representative_title: Option<String>,
        #[serde(default, deserialize_with = "null_as_default")] pinned: bool,
        #[serde(default, skip_serializing_if = "Option::is_none")] pinned_at: Option<String>,
    }
}

impl SessionFamily {
    #[must_use]
    pub fn nests(&self, session_id: &str) -> bool {
        self.representative_id
            .as_deref()
            .is_some_and(|representative| representative != session_id)
    }
}

pub const DEFAULT_FAILURE_MESSAGE: &str =
    "The last response failed. Check the server or provider sign-in.";

pub type SessionList = Page<SessionListItem>;
pub type ItemPage = Page<ConversationItem>;

wire_structs! {
    pub struct SessionListItem {
        opt native_goal: crate::goal::SessionGoalObservation,
        req id: String,
        tri { agent_id: String, agent_name: String, harness: String },
        req { status: SessionStatus, created_at: i64 },
        tri {
            updated_at: i64, title: String, labels: BTreeMap<String, String>, runner_id: String,
            host_id: String, runner_online: bool, host_online: bool, reasoning_effort: String,
            reported_reasoning_effort: NativeReasoningEffort, permission_level: i64, owner: String,
            external_session_id: String, pending_elicitations_count: u64,
            pending_elicitation_mirrors: BTreeMap<String, u32>, background_work_running: bool,
            blocked_on: String, turns_started: u64, workspace: String, git_branch: String,
            archived: bool, comments_count: u64, comments_updated_at: i64, viewer_last_seen: i64,
            viewer_unread: bool, search_snippet: String, parent_session_id: String,
            project_id: String, pull_request: PullRequestSummary, pull_requests_synced: bool,
            family: SessionFamily,
        },
    }
    pub struct SessionSnapshot {
        opt native_goal: crate::goal::SessionGoalObservation,
        req id: String,
        tri { agent_id: String, agent_name: String },
        req status: SessionStatus,
        tri { background_task_count: u64, background_tasks: Vec<BackgroundTaskInfo> },
        req created_at: i64,
        tri {
            updated_at: i64, title: String, labels: BTreeMap<String, String>, runner_id: String,
            host_id: String, runner_online: bool, host_online: bool, host_resumable: bool,
            reasoning_effort: String, reported_reasoning_effort: NativeReasoningEffort,
        },
        def items: Vec<ConversationItem>,
        tri {
            permission_level: i64, sub_agent_name: String, kind: String, parent_session_id: String,
            root_conversation_id: String, llm_model: String, reported_model: String,
            harness: String, model_override: String, cost_control_mode_override: String,
            subagent_routing_override: String, share_workspace_files: bool, context_window: u64,
            last_total_tokens: u64, total_cost_usd: f64, cost_hidden: bool,
            usage_by_model: BTreeMap<String, ModelUsage>, usage_included: bool,
            last_task_error: BTreeMap<String, String>, external_session_id: String,
            permission_mode: String, terminal_launch_args: Vec<String>,
        },
        def { pending_elicitations: Vec<ElicitationRequest>, pending_inputs: Vec<PendingInput> },
        #[serde(default, deserialize_with = "null_as_default", skip_serializing_if = "Vec::is_empty")]
        failed_inputs: Vec<FailedInput>,
        tri {
            workspace: String, git_branch: String, archived: bool, todos: Vec<Value>,
            model_options: Vec<NativeModelOption>, inference_configured: bool,
            inference_error: String, terminal_pending: bool, sandbox_profile: Value,
            sandbox_status: SandboxStatus, mcp_startup: BTreeMap<String, McpServerStartup>,
            active_response_id: String, project_id: String, side_chat_allowed: bool,
            family: SessionFamily,
        },
    }
}

impl SessionListItem {
    #[must_use]
    pub const fn permissions(&self) -> SessionPermissions {
        SessionPermissions {
            level: self.permission_level.value().copied(),
        }
    }
}

impl SessionSnapshot {
    #[must_use]
    pub const fn permissions(&self) -> SessionPermissions {
        SessionPermissions {
            level: self.permission_level.value().copied(),
        }
    }

    #[must_use]
    pub fn failure_message(&self) -> Option<&str> {
        if self.status != SessionStatus::Failed {
            return None;
        }
        Some(
            self.last_task_error
                .value()
                .and_then(|error| error.get("message"))
                .map(String::as_str)
                .filter(|message| !message.trim().is_empty())
                .unwrap_or(DEFAULT_FAILURE_MESSAGE),
        )
    }
}

fn decode_session_object<T: serde::de::DeserializeOwned>(
    value: Value,
    context: &str,
    id: impl FnOnce(&T) -> &str,
) -> Result<T, DecodeError> {
    if !value.is_object() {
        return Err(DecodeError::NotAnObject {
            context: context.to_owned(),
        });
    }
    let decoded: T = decode_as(value, || context.to_owned())?;
    if id(&decoded).is_empty() {
        return Err(DecodeError::missing(context, "id"));
    }
    Ok(decoded)
}

impl FromWire for SessionListItem {
    fn from_value(value: Value) -> Result<Self, DecodeError> {
        decode_session_object(value, "session row", |row: &Self| &row.id)
    }
}

impl FromWire for SessionSnapshot {
    fn from_value(value: Value) -> Result<Self, DecodeError> {
        decode_session_object(value, "session", |snapshot: &Self| &snapshot.id)
    }
}

#[cfg(test)]
#[path = "sessions_tests.rs"]
mod tests;
