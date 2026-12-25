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
    /// Who a row belongs to.
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
    #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
    pub enum RowRole {
        User => "The person using the app.",
        Assistant => "The agent's reply text.",
        Tool => "Tool, lifecycle and other activity rows.",
    }
}

impl RowRole {
    /// A stable lowercase name.
    #[must_use]
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::User => "user",
            Self::Assistant => "assistant",
            Self::Tool => "tool",
        }
    }
}

pub_enums! {
    /// What an activity row shows.
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
    #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
    pub enum ActivityKind {
        ToolCall => "A function call.",
        ToolResult => "A function call result, streamed or committed.",
        NativeTool => "A provider-native tool call (web search, code interpreter, MCP, ...).",
        Reasoning => "A public reasoning summary.",
        Compaction => "Context compaction.",
        Command => "A slash command or skill receipt.",
        Terminal => "A shell-mode terminal command or its output.",
        Routing => "A model routing decision.",
        Resource => "A session resource receipt.",
        Error => "A failure.",
        Unknown => "Content or an event this client does not know, shown through safe display text.",
        Retry => "A retried model or tool call.",
        File => "A generated file.",
        Policy => "A policy denial.",
        ClientTask => "A client-side task the server cancelled.",
        Browser => "A desktop browser action (display only on mobile).",
        Sidechat => "A side question and its answer (`session.btw_sidechat`).",
        SystemNotice => "A runtime `[System: …]` notice the server stored as a user message: a task, timer or terminal event, or a Claude task notification.",
        SubagentMarker => "A sub-agent's start or end (`session.subagent.delegated` and `.returned`).",
        TaskMarker => "A task's start or end, or a plan change (`session.journal.task` and `.plan`).",
        AnsweredDecision => "A read-only question or plan verdict reconstructed from history.",
    }
}

enum_table! {
    impl ActivityKind;
    /// A stable camel-case name (the `NativeLab` raw value).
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

impl ActivityKind {
    /// A muted marker in the chat (a notice, a sub-agent's or a task's start or end): it reports what happened and is never itself a failure.
    #[must_use]
    pub const fn is_marker(self) -> bool {
        matches!(
            self,
            Self::SystemNotice | Self::SubagentMarker | Self::TaskMarker
        )
    }
}

pub_structs! {
    /// One titled block of detail text inside an activity or a session section.
    #[derive(Debug, Clone, PartialEq, Eq, Hash)]
    #[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
    pub struct DetailSection {
        pub id: String => "Stable id within its parent.",
        pub title: String => "Heading.",
        pub text: String => "Sanitised, bounded text.",
        pub is_code: bool => "Render monospaced.",
    }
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

pub_enums! {
    /// What an attachment holds.
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
    #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
    pub enum AttachmentKind {
        Image => "An image.",
        File => "Any other file.",
        Audio => "Audio.",
        Video => "Video.",
    }
}

enum_table! {
    impl AttachmentKind;
    /// A stable lowercase name.
    #[must_use] pub const fn as_str;
    { Image => "image", File => "file", Audio => "audio", Video => "video" }
}

pub_structs! {
    /// A display-only attachment descriptor. Views must not fetch `reference` automatically.
    #[derive(Debug, Clone, PartialEq, Eq, Hash)]
    #[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
    pub struct Attachment {
        pub id: String => "Stable id within the row.",
        pub kind: AttachmentKind => "What it holds.",
        pub title: String => "File name or a generic label.",
        pub reference: Option<String> => "A session file id or a non-embedded URL.",
        pub mime_type: Option<String> => "Media type, when sent.",
        pub is_embedded: bool => "The bytes were inline and have been dropped.",
    }
    /// The typed presentation of a non-text row.
    #[derive(Debug, Clone, PartialEq, Eq, Hash)]
    pub struct Activity {
        pub kind: ActivityKind => "What the row shows.",
        pub title: String => "Headline, for example `Using fixture-model` or `Terminal output`.",
        pub summary: String => "One bounded line or paragraph.",
        pub status: Option<String> => "Status as reported or derived, for example `in_progress`, `completed` or `failed`.",
        pub details: Vec<DetailSection> => "Detail blocks.",
    }
}

impl Activity {
    /// True for errors and failed, error or denied statuses.
    #[must_use]
    pub fn is_failure(&self) -> bool {
        self.kind == ActivityKind::Error
            || (!self.kind.is_marker() && self.status_is(&["failed", "error", "denied"]))
    }

    /// True for routine bookkeeping that belongs in an activity drawer rather than the transcript: resource receipts and finished client tasks.
    #[must_use]
    pub fn is_routine_lifecycle(&self) -> bool {
        if self.is_failure() {
            return false;
        }
        self.kind == ActivityKind::Resource
            || (self.kind == ActivityKind::ClientTask
                && self.status_is(&["cancelled", "canceled", "completed"]))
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
            .find(|detail| detail.id == id)
            .map(|detail| detail.text.as_str())
    }
}

pub_structs! {
    /// One transcript or activity row, keyed by a stable id.
    #[derive(Debug, Clone, PartialEq, Eq, Hash)]
    pub struct Row {
        pub id: String => "Stable id (see above).",
        pub role: RowRole => "Who the row belongs to.",
        pub text: String => "The plain text of the row.",
        pub is_streaming: bool => "The row is still receiving deltas.",
        pub activity: Option<Activity> => "The typed presentation of a non-text row.",
        pub attachments: Vec<Attachment> => "Attachment descriptors.",
        pub call_id: Option<String> => "The tool call the row belongs to.",
        pub response_id: Option<String> => "The response (turn) the row belongs to.",
        pub interrupted: bool => "The reply was cut off by a stop or interrupt.",
        pub startup_delivery: Option<omnigent_protocol::sessions::StartupDelivery> => "The disposition of a startup input which has no transcript item.",
        pub author: Option<String> => "The human author.",
        pub agent: Option<String> => "The agent that wrote it.",
        pub created_at: Option<i64> => "When the server wrote the item, in Unix seconds; live previews have none.",
        pub origin_session_id: Option<String> => "The session that sent a user message with `sys_session_message`; its sender line is not in `text`.",
        pub question_replies: Vec<QuestionReply> => "A user message that is only a reply to Codex async questions: each answered question, in order.",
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

    /// True for a live preview or an event row: rows a persisted item may replace.
    #[must_use]
    pub fn is_ephemeral(&self) -> bool {
        self.id.starts_with(LIVE_PREFIX) || self.id.starts_with(EVENT_PREFIX)
    }

    /// True for a routine lifecycle row with no attachments: it belongs in the activity drawer.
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
        self.activity.as_ref().map(|activity| activity.kind)
    }

    /// True for a sub-agent's handed-back report, shown as its answer: the only agent text that belongs to a tool call.
    #[must_use]
    pub fn is_handback_report(&self) -> bool {
        self.role == RowRole::Assistant && self.activity.is_none() && self.call_id.is_some()
    }
}

pub_enums! {
    /// The session's turn status as the conversation view shows it.
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Default)]
    #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
    pub enum TurnStatus {
        #[default] Idle => "Nothing is running.",
        Running => "A turn or background work is in progress.",
        NeedsResponse => "A decision is pending.",
    }
}

impl TurnStatus {
    /// A stable camel-case name.
    #[must_use]
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Idle => "idle",
            Self::Running => "running",
            Self::NeedsResponse => "needsResponse",
        }
    }
}

pub_enums! {
    /// A configuration value that distinguishes "not reported" from an explicit harness default.
    #[derive(Debug, Clone, PartialEq, Eq, Hash, Default)]
    #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
    pub enum ReportedValue {
        #[default] NotReported => "The server has not said.",
        HarnessDefault => "The server reported `null`: the harness default applies.",
        Value { value: String => "The value as sent." } => "The server reported a value (unknown values are kept verbatim).",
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
            Field::Present(observation) => Some(match &observation.value {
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

pub_structs! {
    /// The session's harness, model and execution settings, as last reported.
    #[derive(Debug, Clone, PartialEq, Eq, Default)]
    pub struct SessionSettings {
        pub agent_id: Option<String> => "The agent.",
        pub harness: Option<String> => "The harness, for example `codex-native`.",
        pub wrapper: Option<String> => "The `omnigent.wrapper` label.",
        pub model_override: ReportedValue => "The requested model override (`model_override`).",
        pub base_model: Option<String> => "The running model, including older servers’ legacy `llm_model` value.",
        pub has_model_report: bool => "A terminal report takes precedence over a legacy snapshot’s inferred default.",
        pub reasoning_effort: ReportedValue => "The reasoning effort (`reasoning_effort`, `session.reasoning_effort`).",
        pub reported_reasoning_effort: Option<ReportedValue> => "The bound harness observation, absent on older servers.",
        pub model_options: Vec<NativeModelOption> => "Native model-picker rows.",
        pub host_id: Option<String> => "The bound host.",
        pub host_online: Option<bool> => "The host is online.",
        pub runner_online: Option<bool> => "The runner is online.",
        pub runner_bound: Option<bool> => "A runner is bound.",
        pub host_resumable: Option<bool> => "A managed host can be woken.",
        pub parent_id: Option<String> => "The parent session of a child.",
        pub side_chat_source_id: Option<String> => "The session a side chat was forked from (its labels); `None` for other sessions.",
        pub is_side_chat: bool => "A side chat by its labels, Codex's `/side` fork included (which names no source).",
        pub closed: bool => "The session takes no more messages (`omnigent.closed`): a closed sub-agent, or a side chat that has ended.",
        pub routing_mode: Option<String> => "`cost_control_mode_override` (for example `on` for smart routing).",
        pub side_chat_allowed: Option<bool> => "Whether the viewer may start side chats here (`side_chat_allowed`); `None` until a read says.",
        pub sandbox_profile: Option<SandboxProfileName> => "The profile the session's sandbox launched with (`sandbox_profile`).",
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

pub_structs! {
    /// Workspace permission from the session detail, independent of its presence in the sidebar.
    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub struct WorkspaceFileAccess {
        pub editor: bool => "The viewer can edit, or the server runs in single-user mode.",
        pub shared: bool => "The session explicitly shares files with read-only viewers.",
    }
    /// Session metadata shown with the conversation.
    #[derive(Debug, Clone, PartialEq, Eq)]
    pub struct SessionHeader {
        pub goal_observation: Option<omnigent_protocol::goal::SessionGoalObservation> => "Latest goal observed in a list row, snapshot or live event.",
        pub id: String => "The session id.",
        pub title: String => "Title.",
        pub status: TurnStatus => "Turn status.",
        pub read_only: bool => "The caller cannot write to the session.",
        pub archived: bool => "Archived.",
        pub workspace_file_access: Option<WorkspaceFileAccess> => "Workspace permission once a session detail has loaded.",
        pub permission_level: Option<i64> => "The caller's permission level.",
        pub failure_message: Option<String> => "A readable failure of the last turn.",
        pub settings: Option<SessionSettings> => "Harness, model and execution settings, once reported.",
        pub sandbox_launch: Option<SandboxLaunch> => "The sandbox launch as last reported, a finished one included.",
        pub metadata_revision: Option<u64> => "The metadata ledger's stamp; newer stamps win (see `reconcile::MetadataLedger`).",
    }
}

impl SessionHeader {
    pub(crate) fn merge_goal(
        &mut self,
        incoming: Option<&omnigent_protocol::goal::SessionGoalObservation>,
    ) -> bool {
        let settings = self.settings.as_ref();
        let next = crate::config::session::newest_scoped_goal(
            settings.and_then(|s| s.harness.as_deref()),
            settings.and_then(|s| s.wrapper.as_deref()),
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
            status: TurnStatus::Idle,
            read_only: false,
            archived: false,
            permission_level: None,
            workspace_file_access: None,
            failure_message: None,
            settings: None,
            sandbox_launch: None,
            goal_observation: None,
            metadata_revision: None,
        }
    }
}

pub_structs! {
    /// A decision request (elicitation) attached to the conversation. A pending one is never hidden.
    #[derive(Debug, Clone, PartialEq, Eq)]
    pub struct Decision {
        pub id: String => "The elicitation id.",
        pub target_session_id: String => "The session to resolve on (a child's id for a mirrored card).",
        pub request: ElicitationRequest => "The request as sent.",
        pub answered: bool => "The user answered it locally; the server has not confirmed yet.",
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

pub_enums! {
    /// The state of one environment's changed-files list.
    #[derive(Debug, Clone, PartialEq, Eq)]
    pub enum ChangedFiles {
        Loading => "Invalidated; the host is refetching it.",
        Loaded { entries: Vec<ChangedFile> => "`(path, status)` pairs in server order." } => "Loaded entries.",
        Failed { message: String => "A readable message." } => "The fetch failed.",
    }
}

pub_structs! {
    /// One changed file.
    #[derive(Debug, Clone, PartialEq, Eq)]
    pub struct ChangedFile {
        pub path: String => "The path.",
        pub status: String => "The status, for example `modified`.",
    }
    /// A `/btw` side question and its answer, shown over the composer until dismissed and never in the transcript.
    #[derive(Debug, Clone, PartialEq, Eq)]
    pub struct QuickAnswer {
        pub question: String => "The question.",
        pub answer: String => "The answer.",
        pub truncated: bool => "The terminal cut the answer short.",
    }
    /// Typed, sparse session metadata reported outside the transcript.
    #[derive(Debug, Clone, PartialEq, Default)]
    pub struct SessionEventState {
        pub status: Option<String> => "The last lifecycle status label, for example `running`, `waiting`, `completed`.",
        pub background_task_count: Option<u64> => "Running background shells.",
        pub background_tasks: Option<Vec<BackgroundTaskInfo>> => "What each running background shell is, reported with the count.",
        pub collaboration_mode: Option<String> => "Codex collaboration mode.",
        pub permission_mode: Option<String> => "Permission mode.",
        pub approval_mode: Option<String> => "Codex approval mode.",
        pub context_tokens: Option<u64> => "Tokens in context.",
        pub context_window: Option<u64> => "Context window.",
        pub total_cost_usd: Option<f64> => "Cumulative cost.",
        pub usage_by_model: Option<BTreeMap<String, ModelUsage>> => "Usage per model.",
        pub cost_hidden: Option<bool> => "The operator hides costs: merging this drops any cost known before.",
        pub todos: Option<Vec<Todo>> => "The native plan.",
        pub viewers: Option<Vec<PresenceViewer>> => "Current viewers.",
        pub mcp_startup: Option<BTreeMap<String, McpServerStartup>> => "MCP server startup states.",
        pub terminal_pending: Option<bool> => "A terminal is being auto-created.",
        pub sandbox: Option<SandboxStatus> => "Managed sandbox launch progress.",
        pub sandbox_settled: Option<bool> => "A session read said no launch is in flight (`sandbox_status: null`): merging it makes a launch that a missed `ready` event left behind ready.",
        pub resources: Option<BTreeMap<String, Map<String, Value>>> => "Live session resources by id.",
        pub terminal_activity: Option<BTreeSet<String>> => "Terminals that produced output.",
        pub children: Option<BTreeMap<String, Map<String, Value>>> => "Child sessions by id: the merged fields the stream reported.",
        pub changed_files: Option<BTreeMap<String, ChangedFiles>> => "Changed files by environment.",
        pub superseded_by: Option<String> => "The session the conversation continues in.",
        pub quick_answer: Option<QuickAnswer> => "The latest `/btw` answer (`session.btw_sidechat`).",
    }
}

fn take_newer<T: Clone>(target: &mut Option<T>, newer: Option<&T>) {
    if let Some(value) = newer {
        *target = Some(value.clone());
    }
}

impl SessionEventState {
    /// Drops the session's cost and each model's, keeping the tokens, as the web does when the operator hides costs.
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
        take!(
            status,
            background_task_count,
            background_tasks,
            collaboration_mode,
            permission_mode,
            approval_mode,
            context_tokens,
            context_window,
            total_cost_usd,
            usage_by_model,
        );
        if newer.cost_hidden == Some(true) {
            self.hide_costs();
        }
        take!(todos, viewers, mcp_startup, terminal_pending);
        if newer.sandbox_settled == Some(true)
            && let Some(sandbox) = &mut self.sandbox
        {
            sandbox.stage = SandboxStage::Ready;
            sandbox.error = None;
            sandbox.details = None;
        }
        take!(
            sandbox,
            resources,
            terminal_activity,
            children,
            changed_files,
            superseded_by,
            quick_answer
        );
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

pub_structs! {
    /// The whole presentable state of one conversation.
    #[derive(Debug, Clone, PartialEq)]
    pub struct ConversationSnapshot {
        pub revision: u64 => "Increases with every published change.",
        pub header: SessionHeader => "Session metadata.",
        pub rows: Vec<Row> => "Rows in chronological order. Ids are unique.",
        pub decisions: Vec<Decision> => "Decision requests, pending or locally answered.",
        pub event_state: SessionEventState => "Sparse session metadata.",
    }
}

impl ConversationSnapshot {
    /// An empty conversation.
    #[must_use]
    pub fn new(header: SessionHeader) -> Self {
        Self {
            revision: 0,
            header,
            rows: Vec::new(),
            decisions: Vec::new(),
            event_state: SessionEventState::default(),
        }
    }

    /// The session id.
    #[must_use]
    pub fn id(&self) -> &str {
        &self.header.id
    }

    /// Decisions the user has not answered.
    pub fn pending_decisions(&self) -> impl Iterator<Item = &Decision> {
        self.decisions.iter().filter(|decision| !decision.answered)
    }

    /// True when any decision is pending.
    #[must_use]
    pub fn has_pending_decisions(&self) -> bool {
        self.pending_decisions().next().is_some()
    }

    /// Rows that belong in the transcript.
    pub fn transcript_rows(&self) -> impl Iterator<Item = &Row> {
        self.rows.iter().filter(|row| !row.is_activity_only())
    }

    /// Routine lifecycle rows that belong in the activity drawer.
    pub fn lifecycle_rows(&self) -> impl Iterator<Item = &Row> {
        self.rows.iter().filter(|row| row.is_activity_only())
    }

    /// The row with `id`.
    #[must_use]
    pub fn row(&self, id: &str) -> Option<&Row> {
        self.rows.iter().find(|row| row.id == id)
    }
}
