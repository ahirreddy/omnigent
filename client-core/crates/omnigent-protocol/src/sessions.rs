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
use crate::wire_enum::{eq_structs, pub_enums, pub_structs, wire_enum, wire_structs};

wire_enum! {
    /// Session lifecycle status (`SessionResponse.status`, `session.status`).
    pub enum SessionStatus {
        Idle = "idle" => "`idle`.",
        Launching = "launching" => "`launching` (stream only; list and snapshot status omit it).",
        Running = "running" => "`running`.",
        Waiting = "waiting" => "`waiting`: background work is still running.",
        Failed = "failed" => "`failed`.",
    }
    /// Managed-sandbox launch stage (`SandboxLaunchStage`).
    pub enum SandboxStage {
        Provisioning = "provisioning" => "`provisioning`.",
        ActionRequired = "action_required" => "`action_required`.",
        Cloning = "cloning" => "`cloning`.",
        Starting = "starting" => "`starting`.",
        Connecting = "connecting" => "`connecting`.",
        Ready = "ready" => "`ready`.",
        Failed = "failed" => "`failed`.",
    }
    /// Per-MCP-server startup state.
    pub enum McpStartupStatus {
        Starting = "starting" => "`starting`.",
        Ready = "ready" => "`ready`.",
        Failed = "failed" => "`failed`.",
        Cancelled = "cancelled" => "`cancelled`.",
    }
}

impl SessionStatus {
    /// True while a turn or background work is in progress.
    #[must_use]
    pub const fn is_busy(&self) -> bool {
        matches!(self, Self::Launching | Self::Running | Self::Waiting)
    }
}

eq_structs! {
    /// The bound harness's reasoning effort.
    pub struct NativeReasoningEffort { tri value: String => "An absent value is unknown.", }
    /// Server failure details (`ErrorDetail`).
    pub struct ErrorDetail {
        req code: String => "Stable classifier.",
        req message: String => "Human-readable message.",
        opt title: String => "Short headline.",
        opt cause: String => "Why it failed.",
        opt remediation: String => "A concrete next step.",
        opt undelivered: bool => "The failed input was not delivered.",
    }
    /// One still-running background shell (`BackgroundTaskInfo`).
    #[derive(Default)]
    pub struct BackgroundTaskInfo {
        opt id: String => "Task id.",
        /// Task type.
        #[serde(default, rename = "type", skip_serializing_if = "Option::is_none")]
        task_type: Option<String>,
        opt status: String => "Task status.",
        opt description: String => "Description.",
        opt command: String => "Command line.",
    }
    /// Managed-sandbox launch progress (`SandboxStatus`).
    pub struct SandboxStatus {
        req stage: SandboxStage => "Launch stage.",
        opt error: String => "Failure message.",
        opt provider: String => "Sandbox provider.",
        opt details: String => "Extra detail.",
    }
    /// One MCP server's startup state (`McpServerStartup`).
    pub struct McpServerStartup {
        req status: McpStartupStatus => "Startup state.",
        opt error: String => "Failure message.",
    }
    /// A reasoning effort a native model supports.
    pub struct ReasoningEffortOption {
        /// The effort value, for example `high`.
        #[serde(rename = "reasoningEffort")]
        reasoning_effort: String,
        opt description: String => "Description.",
    }
    /// One runner-owned native model-picker row (`NativeModelOption`, extra fields allowed).
    pub struct NativeModelOption {
        req id: String => "Model id.",
        opt model: String => "Provider model name.",
        /// Display name; fall back to `id`.
        #[serde(default, rename = "displayName", skip_serializing_if = "Option::is_none")]
        display_name: Option<String>,
        /// Default reasoning effort.
        #[serde(default, rename = "defaultReasoningEffort", skip_serializing_if = "Option::is_none")]
        default_reasoning_effort: Option<String>,
        /// Supported reasoning efforts.
        #[serde(default, rename = "supportedReasoningEfforts", deserialize_with = "null_as_default")]
        supported_reasoning_efforts: Vec<ReasoningEffortOption>,
        /// The default model.
        #[serde(default, rename = "isDefault", skip_serializing_if = "Option::is_none")]
        is_default: Option<bool>,
        opt hidden: bool => "Hidden from the picker.",
        /// Other provider fields.
        #[serde(flatten)]
        extra: Map<String, Value>,
    }
    /// A message accepted but not yet consumed (`pending_inputs`).
    pub struct PendingInput {
        req pending_id: String => "Correlates with the POST acknowledgement and `cleared_pending_id`.",
        /// Content blocks.
        #[serde(deserialize_with = "content::content_parts")]
        content: Vec<ContentPart>,
        opt created_by: String => "The sender, when recorded.",
    }
    /// An input which stopped waiting for delivery, with its nearest transcript neighbors.
    pub struct FailedInput {
        /// Message content and submitting identity.
        #[serde(flatten)]
        input: PendingInput,
        /// Older servers reported refused and unacknowledged submissions in the same array.
        #[serde(default)]
        delivery_outcome: StartupDelivery,
        opt preceding_item_ids: Vec<String> => "Items saved before the input, newest first.",
        opt following_item_ids: Vec<String> => "Items saved after the input, oldest first.",
    }
}

wire_structs! {
    /// Cumulative usage for one model (`ModelUsage`).
    #[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
    pub struct ModelUsage {
        opt input_tokens: u64 => "Input tokens.",
        opt output_tokens: u64 => "Output tokens.",
        opt total_tokens: u64 => "Total tokens.",
        opt cache_read_input_tokens: u64 => "Cache-read input tokens.",
        opt cache_creation_input_tokens: u64 => "Cache-creation input tokens.",
        opt total_cost_usd: f64 => "Cost in USD.",
    }
    /// A linked pull request (`SessionPullRequestSummary`).
    #[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
    pub struct PullRequestSummary {
        req url: String => "PR URL.",
        req provider: String => "Provider id, for example `github`.",
        req repository: String => "Repository.",
        req number: u64 => "PR number.",
        opt title: String => "Title.",
        opt state: String => "State, for example `open`.",
        def is_draft: bool => "Draft PR.",
        opt provider_display: BTreeMap<String, String> => "Provider display labels.",
        opt state_checked_at: f64 => "When the state was last checked (Unix seconds).",
    }
}

impl SandboxStatus {
    /// Whether the sandbox is still on its way up: any stage before `ready`, and not `failed`.
    #[must_use]
    pub const fn is_launching(&self) -> bool {
        !matches!(self.stage, SandboxStage::Ready | SandboxStage::Failed)
    }
}

pub_enums! {
    /// How far a failed startup submission got before the server stopped waiting for it.
    #[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Hash, Serialize, Deserialize)]
    #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
    #[serde(rename_all = "snake_case")]
    pub enum StartupDelivery {
        NotDelivered => "The server knows that the input did not reach the harness.",
        #[default] #[serde(other)] Unconfirmed => "Delivery was attempted without a receipt, or an older server did not distinguish the cause.",
    }
}

/// The caller's permission level on a session (`permission_level`): 1 view and pin, 2 edit and rename, 4 owner.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub struct SessionPermissions {
    /// The level as sent.
    pub level: Option<i64>,
}

impl SessionPermissions {
    /// Below edit level.
    #[must_use]
    pub const fn is_read_only(self) -> bool {
        !self.can_rename()
    }

    /// Level 1 or above.
    #[must_use]
    pub const fn can_pin(self) -> bool {
        matches!(self.level, Some(level) if level >= 1)
    }

    /// Level 2 or above.
    #[must_use]
    pub const fn can_rename(self) -> bool {
        matches!(self.level, Some(level) if level >= 2)
    }

    /// Owner level (4) or above.
    #[must_use]
    pub const fn can_archive(self) -> bool {
        matches!(self.level, Some(level) if level >= 4)
    }
}

pub_structs! {
    /// The session family a row belongs to (`SessionFamily`): independent root sessions grouped under one representative.
    #[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
    #[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
    pub struct SessionFamily {
        pub id: String => "The family id: the original source session's id.",
        #[serde(default, skip_serializing_if = "Option::is_none")] pub representative_id: Option<String> => "The representative: the oldest active owned member, else the oldest retained one.",
        #[serde(default, skip_serializing_if = "Option::is_none")] pub representative_title: Option<String> => "The representative's title.",
        #[serde(default, deserialize_with = "null_as_default")] pub pinned: bool => "The caller pinned the family.",
        #[serde(default, skip_serializing_if = "Option::is_none")] pub pinned_at: Option<String> => "The family pin's sort key (epoch milliseconds, or a drag-order value).",
    }
}

impl SessionFamily {
    /// Whether the row `session_id` is a member nested under another representative.
    #[must_use]
    pub fn nests(&self, session_id: &str) -> bool {
        self.representative_id
            .as_deref()
            .is_some_and(|representative| representative != session_id)
    }
}

/// The failure text shown when a failed session has no `last_task_error` message.
pub const DEFAULT_FAILURE_MESSAGE: &str =
    "The last response failed. Check the server or provider sign-in.";

/// `GET /v1/sessions` (`SessionList`).
pub type SessionList = Page<SessionListItem>;

/// `GET /v1/sessions/{id}/items`.
pub type ItemPage = Page<ConversationItem>;

wire_structs! {
    /// One row of `GET /v1/sessions` or of a `/v1/sessions/updates` frame (`SessionListItem`).
    #[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
    pub struct SessionListItem {
        opt native_goal: crate::goal::SessionGoalObservation => "Latest observation from the session's native harness.",
        req id: String => "Session id.",
        tri agent_id: String => "Bound agent id.",
        tri agent_name: String => "Bound agent name.",
        tri harness: String => "Canonical harness.",
        req status: SessionStatus => "Lifecycle status.",
        req created_at: i64 => "Unix seconds.",
        tri updated_at: i64 => "Unix seconds.",
        tri title: String => "Title.",
        tri labels: BTreeMap<String, String> => "Session labels.",
        tri runner_id: String => "Bound runner.",
        tri host_id: String => "Launching host.",
        tri runner_online: bool => "Runner liveness.",
        tri host_online: bool => "Host tunnel liveness.",
        tri reasoning_effort: String => "Reasoning-effort hint.",
        tri reported_reasoning_effort: NativeReasoningEffort => "Effective effort observed on the running terminal.",
        tri permission_level: i64 => "The caller's permission level.",
        tri owner: String => "Owner identity.",
        tri external_session_id: String => "Runtime-native session id.",
        tri pending_elicitations_count: u64 => "Outstanding approval prompts.",
        tri pending_elicitation_mirrors: BTreeMap<String, u32> => "Counts by originating session for mirrored pending requests.",
        tri background_work_running: bool => "Work outlives the ended turn.",
        tri blocked_on: String => "What a `running` session's agent is parked on in its terminal.",
        tri turns_started: u64 => "How often the session has gone from idle or failed to working.",
        tri workspace: String => "Workspace path.",
        tri git_branch: String => "Git branch.",
        tri archived: bool => "Archived.",
        tri comments_count: u64 => "Comment count.",
        tri comments_updated_at: i64 => "Last comment time.",
        tri viewer_last_seen: i64 => "When the caller last viewed the session.",
        tri viewer_unread: bool => "Unread for the caller.",
        tri search_snippet: String => "Search excerpt (list search only).",
        tri parent_session_id: String => "Parent of a sub-agent session.",
        tri project_id: String => "Project.",
        tri pull_request: PullRequestSummary => "Linked pull request.",
        tri pull_requests_synced: bool => "PR state synced.",
        tri family: SessionFamily => "Its session family.",
    }
    /// `GET /v1/sessions/{id}` (`SessionResponse`): the snapshot used for hydration and reconnect.
    #[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
    pub struct SessionSnapshot {
        opt native_goal: crate::goal::SessionGoalObservation => "Latest observation from the session's native harness.",
        req id: String => "Session id.",
        tri agent_id: String => "Bound agent id.",
        tri agent_name: String => "Bound agent name.",
        req status: SessionStatus => "Lifecycle status.",
        tri background_task_count: u64 => "Running background shells.",
        tri background_tasks: Vec<BackgroundTaskInfo> => "Running background shell details.",
        req created_at: i64 => "Unix seconds.",
        tri updated_at: i64 => "Unix seconds.",
        tri title: String => "Title.",
        tri labels: BTreeMap<String, String> => "Session labels.",
        tri runner_id: String => "Bound runner.",
        tri host_id: String => "Launching host.",
        tri runner_online: bool => "Runner liveness.",
        tri host_online: bool => "Host tunnel liveness.",
        tri host_resumable: bool => "A dormant host can be woken.",
        tri reasoning_effort: String => "Reasoning-effort hint.",
        tri reported_reasoning_effort: NativeReasoningEffort => "Observation from the bound harness.",
        def items: Vec<ConversationItem> => "Committed items, oldest first.",
        tri permission_level: i64 => "The caller's permission level.",
        tri sub_agent_name: String => "Sub-agent name.",
        tri kind: String => "`default` or `sub_agent`.",
        tri parent_session_id: String => "Parent of a sub-agent session.",
        tri root_conversation_id: String => "Spawn-tree root.",
        tri llm_model: String => "The model the session is actually on.",
        tri reported_model: String => "The harness observation alone.",
        tri harness: String => "Canonical harness.",
        tri model_override: String => "Per-session model override.",
        tri cost_control_mode_override: String => "Cost-control mode override.",
        tri subagent_routing_override: String => "Subagent-routing override.",
        tri share_workspace_files: bool => "Owner shares workspace files.",
        tri context_window: u64 => "Context window in tokens.",
        tri last_total_tokens: u64 => "Last turn's total tokens.",
        tri total_cost_usd: f64 => "Cumulative cost in USD.",
        tri cost_hidden: bool => "The operator hides costs (`OMNIGENT_HIDE_COST`).",
        tri usage_by_model: BTreeMap<String, ModelUsage> => "Per-model usage.",
        tri usage_included: bool => "False when usage aggregation was skipped.",
        tri last_task_error: BTreeMap<String, String> => "The most recent task error.",
        tri external_session_id: String => "Runtime-native session id.",
        tri permission_mode: String => "Effective permission mode resolved by the server.",
        tri terminal_launch_args: Vec<String> => "Native terminal launch args.",
        def pending_elicitations: Vec<ElicitationRequest> => "Outstanding approval prompts.",
        def pending_inputs: Vec<PendingInput> => "Accepted messages awaiting consumption.",
        /// Durable startup messages the server stopped waiting to deliver or confirm.
        #[serde(default, deserialize_with = "null_as_default", skip_serializing_if = "Vec::is_empty")]
        failed_inputs: Vec<FailedInput>,
        tri workspace: String => "Workspace path.",
        tri git_branch: String => "Git branch.",
        tri archived: bool => "Archived.",
        tri todos: Vec<Value> => "Native plan items, as sent.",
        tri model_options: Vec<NativeModelOption> => "Native model-picker rows.",
        tri inference_configured: bool => "Inference is configured.",
        tri inference_error: String => "Inference configuration error.",
        tri terminal_pending: bool => "The runner is auto-creating a terminal.",
        tri sandbox_profile: Value => "Managed sandbox profile, as sent.",
        tri sandbox_status: SandboxStatus => "Managed sandbox launch progress.",
        tri mcp_startup: BTreeMap<String, McpServerStartup> => "MCP server startup states.",
        tri active_response_id: String => "The in-flight turn's response id.",
        tri project_id: String => "Project.",
        tri side_chat_allowed: bool => "The caller may start side chats here.",
        tri family: SessionFamily => "Its session family.",
    }
}

impl SessionListItem {
    /// The caller's capabilities.
    #[must_use]
    pub const fn permissions(&self) -> SessionPermissions {
        SessionPermissions {
            level: self.permission_level.value().copied(),
        }
    }
}

impl SessionSnapshot {
    /// The caller's capabilities.
    #[must_use]
    pub const fn permissions(&self) -> SessionPermissions {
        SessionPermissions {
            level: self.permission_level.value().copied(),
        }
    }

    /// For a failed session, `last_task_error.message` or [`DEFAULT_FAILURE_MESSAGE`].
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
