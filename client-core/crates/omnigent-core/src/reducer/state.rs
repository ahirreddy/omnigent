//! The conversation state the reducer folds history and live events into.

use std::collections::{BTreeMap, BTreeSet};

use omnigent_protocol::ElicitationRequest;
use omnigent_protocol::events::{PresenceViewer, Todo};
use omnigent_protocol::question_reply::QuestionReply;
use omnigent_protocol::sessions::{
    BackgroundTaskInfo, McpServerStartup, ModelUsage, NativeModelOption, SandboxStage,
    SandboxStatus,
};
use serde_json::{Map, Value};

use crate::macros::{enum_table, pub_enums, pub_structs};
use crate::sandbox_state::{SandboxLaunch, SandboxProfileName};

/// Bound on keyed session records (resources, children, changed-file environments).
pub const MAX_RECORDS: usize = 500;

/// Prefix of live previews that a persisted item replaces.
pub const LIVE_PREFIX: &str = "live:";
/// Prefix of rows synthesised from display-only stream events.
pub const EVENT_PREFIX: &str = "event:";

pub_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum RowRole { User, Assistant, Tool }
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum ActivityKind {
        ToolCall, ToolResult, NativeTool, Reasoning, Compaction, Command, Terminal, Routing, Resource, Error, Unknown,
        Retry, File, Policy, ClientTask, Browser, Sidechat, SystemNotice, SubagentMarker, TaskMarker, AnsweredDecision
    }
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum AttachmentKind { Image, File, Audio, Video }
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Default)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum TurnStatus { #[default] Idle, Running, NeedsResponse }
    #[derive(Debug, Clone, PartialEq, Eq, Hash, Default)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum ReportedValue { #[default] NotReported, HarnessDefault, Value { value: String } }
    #[derive(Debug, Clone, PartialEq, Eq)] pub enum ChangedFiles { Loading, Loaded { entries: Vec<ChangedFile> }, Failed { message: String } }
}

enum_table! {
    impl RowRole;
    /// Stable lowercase name.
    #[must_use] pub const fn as_str;
    { User => "user", Assistant => "assistant", Tool => "tool" }
}

enum_table! {
    impl ActivityKind;
    /// Stable camelCase name.
    #[must_use] pub const fn as_str;
    {
        ToolCall => "toolCall", ToolResult => "toolResult", NativeTool => "nativeTool",
        Reasoning => "reasoning", Compaction => "compaction", Command => "command",
        Terminal => "terminal", Routing => "routing", Resource => "resource", Error => "error",
        Unknown => "unknown", Retry => "retry", File => "file", Policy => "policy",
        ClientTask => "clientTask", Browser => "browser", Sidechat => "sidechat",
        SystemNotice => "systemNotice", SubagentMarker => "subagentMarker",
        TaskMarker => "taskMarker", AnsweredDecision => "answeredDecision",
    }
}

enum_table! {
    impl AttachmentKind;
    /// Stable lowercase name.
    #[must_use] pub const fn as_str;
    { Image => "image", File => "file", Audio => "audio", Video => "video" }
}

enum_table! {
    impl TurnStatus;
    /// Stable camelCase name.
    #[must_use] pub const fn as_str;
    { Idle => "idle", Running => "running", NeedsResponse => "needsResponse" }
}

impl ActivityKind {
    /// Whether this row is a muted runtime marker (never a failure).
    #[must_use]
    pub const fn is_marker(self) -> bool {
        matches!(
            self,
            Self::SystemNotice | Self::SubagentMarker | Self::TaskMarker
        )
    }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct DetailSection { pub id: String, pub title: String, pub text: String, pub is_code: bool }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct Attachment {
        pub id: String, pub kind: AttachmentKind, pub title: String, pub reference: Option<String>, pub mime_type: Option<String>, pub is_embedded: bool,
    }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] pub struct Activity { pub kind: ActivityKind, pub title: String, pub summary: String, pub status: Option<String>, pub details: Vec<DetailSection> }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] pub struct Row {
        pub id: String, pub role: RowRole, pub text: String, pub is_streaming: bool, pub activity: Option<Activity>, pub attachments: Vec<Attachment>,
        pub call_id: Option<String>, pub response_id: Option<String>, pub interrupted: bool, pub startup_delivery: Option<omnigent_protocol::sessions::StartupDelivery>,
        pub author: Option<String>, pub agent: Option<String>, pub created_at: Option<i64>, pub origin_session_id: Option<String>, pub question_replies: Vec<QuestionReply>,
    }
    #[derive(Debug, Clone, PartialEq, Eq, Default)] pub struct SessionSettings {
        pub agent_id: Option<String>, pub harness: Option<String>, pub wrapper: Option<String>, pub model_override: ReportedValue, pub base_model: Option<String>,
        pub has_model_report: bool, pub reasoning_effort: ReportedValue, pub reported_reasoning_effort: Option<ReportedValue>, pub model_options: Vec<NativeModelOption>,
        pub host_id: Option<String>, pub host_online: Option<bool>, pub runner_online: Option<bool>, pub runner_bound: Option<bool>, pub host_resumable: Option<bool>,
        pub parent_id: Option<String>, pub side_chat_source_id: Option<String>, pub is_side_chat: bool, pub closed: bool, pub routing_mode: Option<String>,
        pub side_chat_allowed: Option<bool>, pub sandbox_profile: Option<SandboxProfileName>,
    }
    #[derive(Debug, Clone, Copy, PartialEq, Eq)] pub struct WorkspaceFileAccess { pub editor: bool, pub shared: bool }
    #[derive(Debug, Clone, PartialEq, Eq, Default)] pub struct SessionHeader {
        pub goal_observation: Option<omnigent_protocol::goal::SessionGoalObservation>, pub id: String, pub title: String, pub status: TurnStatus,
        pub read_only: bool, pub archived: bool, pub workspace_file_access: Option<WorkspaceFileAccess>, pub permission_level: Option<i64>,
        pub failure_message: Option<String>, pub settings: Option<SessionSettings>, pub sandbox_launch: Option<SandboxLaunch>, pub metadata_revision: Option<u64>,
    }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct Decision { pub id: String, pub target_session_id: String, pub request: ElicitationRequest, pub answered: bool }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct ChangedFile { pub path: String, pub status: String }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct QuickAnswer { pub question: String, pub answer: String, pub truncated: bool }
    #[derive(Debug, Clone, PartialEq, Default)] pub struct SessionEventState {
        pub status: Option<String>, pub background_task_count: Option<u64>, pub background_tasks: Option<Vec<BackgroundTaskInfo>>,
        pub collaboration_mode: Option<String>, pub permission_mode: Option<String>, pub approval_mode: Option<String>,
        pub context_tokens: Option<u64>, pub context_window: Option<u64>, pub total_cost_usd: Option<f64>,
        pub usage_by_model: Option<BTreeMap<String, ModelUsage>>, pub cost_hidden: Option<bool>, pub todos: Option<Vec<Todo>>,
        pub viewers: Option<Vec<PresenceViewer>>, pub mcp_startup: Option<BTreeMap<String, McpServerStartup>>, pub terminal_pending: Option<bool>,
        pub sandbox: Option<SandboxStatus>, pub sandbox_settled: Option<bool>, pub resources: Option<BTreeMap<String, Map<String, Value>>>,
        pub terminal_activity: Option<BTreeSet<String>>, pub children: Option<BTreeMap<String, Map<String, Value>>>,
        pub changed_files: Option<BTreeMap<String, ChangedFiles>>, pub superseded_by: Option<String>, pub quick_answer: Option<QuickAnswer>,
    }
    #[derive(Debug, Clone, PartialEq, Default)] pub struct ConversationSnapshot { pub revision: u64, pub header: SessionHeader, pub rows: Vec<Row>, pub decisions: Vec<Decision>, pub event_state: SessionEventState }
}

impl DetailSection {
    /// A detail section.
    #[must_use]
    pub fn new(id: &str, title: &str, text: impl Into<String>, is_code: bool) -> Self {
        Self {
            id: id.to_owned(),
            title: title.to_owned(),
            text: text.into(),
            is_code,
        }
    }
}

impl Activity {
    /// True for errors and failed, error or denied statuses.
    #[must_use]
    pub fn is_failure(&self) -> bool {
        self.kind == ActivityKind::Error
            || (!self.kind.is_marker() && self.status_is(&["failed", "error", "denied"]))
    }

    /// True for routine bookkeeping that belongs in an activity drawer rather than the transcript.
    #[must_use]
    pub fn is_routine_lifecycle(&self) -> bool {
        !self.is_failure()
            && (self.kind == ActivityKind::Resource
                || (self.kind == ActivityKind::ClientTask
                    && self.status_is(&["cancelled", "canceled", "completed"])))
    }

    fn status_is(&self, values: &[&str]) -> bool {
        let status = self.status.as_deref().unwrap_or_default().to_lowercase();
        values.contains(&status.as_str())
    }

    /// The text of the detail section with `id`.
    #[must_use]
    pub fn detail(&self, id: &str) -> Option<&str> {
        self.details
            .iter()
            .find(|d| d.id == id)
            .map(|d| d.text.as_str())
    }
}

impl Row {
    /// A plain row with no activity.
    #[must_use]
    pub fn text(id: impl Into<String>, role: RowRole, text: impl Into<String>) -> Self {
        Self {
            id: id.into(),
            role,
            text: text.into(),
            is_streaming: false,
            activity: None,
            attachments: Vec::new(),
            call_id: None,
            response_id: None,
            interrupted: false,
            startup_delivery: None,
            author: None,
            agent: None,
            created_at: None,
            origin_session_id: None,
            question_replies: Vec::new(),
        }
    }

    /// True for a live preview or an event row that a persisted item may replace.
    #[must_use]
    pub fn is_ephemeral(&self) -> bool {
        self.id.starts_with(LIVE_PREFIX) || self.id.starts_with(EVENT_PREFIX)
    }

    /// True for a routine lifecycle row with no attachments.
    #[must_use]
    pub fn is_activity_only(&self) -> bool {
        self.role == RowRole::Tool
            && self
                .activity
                .as_ref()
                .is_some_and(Activity::is_routine_lifecycle)
            && self.attachments.is_empty()
    }

    /// The kind of the row's activity.
    #[must_use]
    pub fn activity_kind(&self) -> Option<ActivityKind> {
        self.activity.as_ref().map(|a| a.kind)
    }

    /// True for a sub-agent's handed-back report shown as an assistant answer.
    #[must_use]
    pub fn is_handback_report(&self) -> bool {
        self.role == RowRole::Assistant && self.activity.is_none() && self.call_id.is_some()
    }
}

impl ReportedValue {
    pub(crate) fn observation(
        field: &omnigent_protocol::Field<omnigent_protocol::sessions::NativeReasoningEffort>,
    ) -> Option<Self> {
        use omnigent_protocol::Field;
        match field {
            Field::Absent => None,
            Field::Null => Some(Self::NotReported),
            Field::Present(obs) => Some(match &obs.value {
                Field::Absent => Self::NotReported,
                Field::Null => Self::HarnessDefault,
                Field::Present(value) => Self::Value {
                    value: value.clone(),
                },
            }),
        }
    }

    /// The value, when one was reported.
    #[must_use]
    pub fn value(&self) -> Option<&str> {
        match self {
            Self::Value { value } => Some(value),
            Self::NotReported | Self::HarnessDefault => None,
        }
    }

    /// True once the server reported a value or `null`.
    #[must_use]
    pub const fn is_reported(&self) -> bool {
        !matches!(self, Self::NotReported)
    }

    /// From a reported optional value (`None` is an explicit `null`).
    #[must_use]
    pub fn reported(value: Option<String>) -> Self {
        value.map_or(Self::HarnessDefault, |value| Self::Value { value })
    }
}

impl SessionSettings {
    pub(crate) fn observe_model(&mut self, model: &omnigent_protocol::Field<String>) {
        if model.is_reported() {
            model.clone().apply_to(&mut self.base_model);
            self.has_model_report = true;
        }
    }
}

impl SessionHeader {
    pub(crate) fn merge_goal(
        &mut self,
        incoming: Option<&omnigent_protocol::goal::SessionGoalObservation>,
    ) -> bool {
        let s = self.settings.as_ref();
        let next = crate::config::session::newest_scoped_goal(
            s.and_then(|s| s.harness.as_deref()),
            s.and_then(|s| s.wrapper.as_deref()),
            self.goal_observation.as_ref(),
            incoming,
        );
        if next == self.goal_observation.as_ref() {
            return false;
        }
        self.goal_observation = next.cloned();
        true
    }

    /// A header with only an id and title, idle and writable.
    #[must_use]
    pub fn new(id: impl Into<String>, title: impl Into<String>) -> Self {
        Self {
            id: id.into(),
            title: title.into(),
            ..Self::default()
        }
    }
}

impl Decision {
    /// A pending decision from a request carried by `session_id`'s stream or snapshot.
    #[must_use]
    pub fn pending(request: ElicitationRequest, session_id: &str) -> Self {
        Self {
            id: request.elicitation_id.clone(),
            target_session_id: request.target_session(session_id).to_owned(),
            request,
            answered: false,
        }
    }
}

fn take_newer<T: Clone>(target: &mut Option<T>, newer: Option<&T>) {
    if let Some(value) = newer {
        *target = Some(value.clone());
    }
}

impl SessionEventState {
    /// Drops the session's cost and each model's, keeping tokens.
    pub fn hide_costs(&mut self) {
        self.total_cost_usd = None;
        if let Some(models) = &mut self.usage_by_model {
            for usage in models.values_mut() {
                usage.total_cost_usd = None;
            }
        }
    }

    /// Replaces every field `newer` reports.
    pub fn merge(&mut self, newer: &Self) {
        macro_rules! take {
            ($($field:ident),+ $(,)?) => { $(take_newer(&mut self.$field, newer.$field.as_ref());)+ };
        }
        take! { status, background_task_count, background_tasks, collaboration_mode, permission_mode, approval_mode, context_tokens, context_window, total_cost_usd, usage_by_model }
        if newer.cost_hidden == Some(true) {
            self.hide_costs();
        }
        take! { todos, viewers, mcp_startup, terminal_pending }
        if newer.sandbox_settled == Some(true)
            && let Some(sandbox) = &mut self.sandbox
        {
            sandbox.stage = SandboxStage::Ready;
            sandbox.error = None;
            sandbox.details = None;
        }
        take! { sandbox, resources, terminal_activity, children, changed_files, superseded_by, quick_answer }
    }
}

pub(super) fn update_record<T>(
    records: &mut Option<BTreeMap<String, T>>,
    id: &str,
    value: Option<T>,
) {
    if id.is_empty() {
        return;
    }
    let records = records.get_or_insert_with(BTreeMap::new);
    match value {
        Some(value) => {
            records.insert(id.to_owned(), value);
        }
        None => {
            records.remove(id);
        }
    }
    if records.len() > MAX_RECORDS {
        records.pop_first();
    }
}

impl ConversationSnapshot {
    /// An empty conversation.
    #[must_use]
    pub fn new(header: SessionHeader) -> Self {
        Self {
            header,
            ..Self::default()
        }
    }

    /// The session id.
    #[must_use]
    pub fn id(&self) -> &str {
        &self.header.id
    }

    /// Decisions the user has not answered.
    pub fn pending_decisions(&self) -> impl Iterator<Item = &Decision> {
        self.decisions.iter().filter(|d| !d.answered)
    }

    /// True when any decision is pending.
    #[must_use]
    pub fn has_pending_decisions(&self) -> bool {
        self.pending_decisions().next().is_some()
    }

    /// Rows that belong in the transcript.
    pub fn transcript_rows(&self) -> impl Iterator<Item = &Row> {
        self.rows.iter().filter(|r| !r.is_activity_only())
    }

    /// Routine lifecycle rows that belong in the activity drawer.
    pub fn lifecycle_rows(&self) -> impl Iterator<Item = &Row> {
        self.rows.iter().filter(|r| r.is_activity_only())
    }

    /// The row with `id`.
    #[must_use]
    pub fn row(&self, id: &str) -> Option<&Row> {
        self.rows.iter().find(|r| r.id == id)
    }
}
