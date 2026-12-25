//! Live stream event models (`ServerStreamEvent` union with an `Unknown` fallback).

use std::collections::BTreeMap;

use serde::ser::{Error as _, SerializeMap};
use serde::{Deserialize, Deserializer, Serialize, Serializer};
use serde_json::{Map, Value};

use crate::display;
use crate::elicitation::{ElicitationRequest, ElicitationResolved};
use crate::error::{DecodeError, FromWire, decode_as, serialized_object};
use crate::items::{ConversationItem, ErrorSource};
use crate::sessions::{
    BackgroundTaskInfo, ErrorDetail, McpServerStartup, ModelUsage, SandboxStage, SessionStatus,
};
use crate::wire_enum::{eq_structs, pub_structs, wire_enum, wire_structs};

wire_enum! {
    /// `session.codex_approval_mode.approval_mode`.
    pub enum CodexApprovalMode {
        AskForApproval = "ask-for-approval" => "`ask-for-approval`.",
        ApproveForMe = "approve-for-me" => "`approve-for-me`.",
        FullAccess = "full-access" => "`full-access`.",
        ReadOnly = "read-only" => "`read-only`.",
    }
    /// `session.superseded.reason`.
    pub enum SupersededReason {
        Clear = "clear" => "`clear`: the conversation was cleared into a new session.",
    }
    /// `ResponseObject.status`.
    pub enum ResponseStatus {
        Queued = "queued" => "`queued`.",
        InProgress = "in_progress" => "`in_progress`.",
        Completed = "completed" => "`completed`.",
        Failed = "failed" => "`failed`.",
        Cancelled = "cancelled" => "`cancelled`.",
        Incomplete = "incomplete" => "`incomplete`.",
    }
    /// A native plan item's status.
    pub enum TodoStatus {
        Pending = "pending" => "`pending`.",
        InProgress = "in_progress" => "`in_progress`.",
        Completed = "completed" => "`completed`.",
    }
}

macro_rules! session_eq_events {
    ( $( $(#[$meta:meta])* pub struct $name:ident { $($body:tt)* } )+ ) => {
        $(
            $crate::wire_enum::wire_struct! {
                $(#[$meta])*
                #[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
                pub struct $name {
                    opt conversation_id: String => "The session.",
                    $($body)*
                }
            }
        )+
    };
}

session_eq_events! {
    /// `session.status`.
    pub struct SessionStatusEvent {
        req status: SessionStatus => "The new status.",
        opt response_id: String => "The turn the status is about.",
        opt error: ErrorDetail => "Why the session failed.",
        tri background_task_count: u64 => "Running background shells.",
        tri background_tasks: Vec<BackgroundTaskInfo> => "Running background shell details.",
        opt blocked_on: String => "What a `waiting` session is blocked on.",
    }
    /// `session.background_tasks`: a session's background tasks changed between its turns.
    pub struct SessionBackgroundTasksEvent {
        req background_task_count: u64 => "Background tasks still running.",
        def background_tasks: Vec<BackgroundTaskInfo> => "What each counted task is.",
    }
    /// `session.journal.appended`: an entry was appended to the session's journal.
    pub struct SessionJournalAppendedEvent { req entry: JournalEntryRef => "The new entry.", }
    /// `session.model`.
    pub struct SessionModelEvent { tri model: String => "The model, as reported.", }
    /// `session.title`.
    pub struct SessionTitleEvent { req title: String => "The new title.", }
    /// `session.reasoning_effort`.
    pub struct SessionReasoningEffortEvent {
        tri reasoning_effort: String => "The effort.",
        tri reported_reasoning_effort: crate::sessions::NativeReasoningEffort => "Bound terminal observation.",
    }
    /// `session.collaboration_mode`.
    pub struct SessionCollaborationModeEvent { req mode: String => "The mode, as sent.", }
    /// `session.permission_mode`.
    pub struct SessionPermissionModeEvent { req permission_mode: String => "The mode, as sent.", }
    /// `session.codex_approval_mode`.
    pub struct SessionCodexApprovalModeEvent { req approval_mode: CodexApprovalMode => "The mode.", }
    /// `session.agent_changed`.
    pub struct SessionAgentChangedEvent {
        req agent_id: String => "The new agent id.",
        req agent_name: String => "The new agent name.",
    }
    /// `session.todos`: replaces the whole plan.
    pub struct SessionTodosEvent { req todos: Vec<Value> => "Plan items as sent.", }
    /// `session.terminal_pending`.
    pub struct SessionTerminalPendingEvent { req pending: bool => "True while the runner auto-creates a terminal.", }
    /// `session.sandbox_status`.
    pub struct SessionSandboxStatusEvent {
        req stage: SandboxStage => "Launch stage.",
        opt error: String => "Failure message.",
        opt provider: String => "Provider.",
        opt details: String => "Extra detail.",
    }
    /// `session.mcp_startup`: replaces the whole server map.
    pub struct SessionMcpStartupEvent { req servers: BTreeMap<String, McpServerStartup> => "Startup state by server name.", }
    /// `session.model_options`: refetch the model options.
    pub struct SessionModelOptionsEvent {}
    /// `session.created`: a child session started (on the parent's stream).
    pub struct SessionCreatedEvent {
        req child_session_id: String => "The child.",
        opt agent_id: String => "The child's agent.",
        opt parent_session_id: String => "The child's parent.",
    }
    /// `session.superseded`: the conversation continues in another session.
    pub struct SessionSupersededEvent {
        req target_conversation_id: String => "The session to open instead.",
        opt reason: SupersededReason => "Why.",
    }
    /// `session.btw_sidechat`: a side question and its answer.
    pub struct SessionBtwSidechatEvent {
        req question: String => "The question.",
        req answer: String => "The answer.",
        def truncated: bool => "The answer was cut.",
    }
    /// `session.presence`: replaces the viewer list.
    pub struct SessionPresenceEvent { req viewers: Vec<PresenceViewer> => "Current viewers.", }
    /// `session.child_session.updated`.
    pub struct SessionChildSessionUpdatedEvent {
        req child_session_id: String => "The child.",
        req child: Map<String, Value> => "The child's changed fields, as sent.",
    }
    /// `response.policy_denied`.
    pub struct PolicyDeniedEvent {
        def reason: String => "Why.",
        def phase: String => "Policy phase.",
    }
}

eq_structs! {
    /// The identity of a `session.journal.appended` entry (`SessionJournalEntry`).
    pub struct JournalEntryRef {
        req id: String => "Entry id.",
        req position: u64 => "The entry's place in the journal: 0, 1, 2, ...",
        opt kind: String => "The entry kind, for example `plan` or `status`.",
        /// The entry's other fields as sent.
        #[serde(flatten)]
        fields: Map<String, Value>,
    }
    /// A native harness set, changed or cleared this session's goal.
    pub struct SessionGoalEvent {
        req conversation_id: String => "The session whose harness reported this goal.",
        /// The same timestamped observation served in session snapshots.
        #[serde(flatten)]
        observation: crate::goal::SessionGoalObservation,
    }
    /// The nested payload of `session.input.consumed`.
    pub struct InputConsumed {
        req item_id: String => "The persisted item id.",
        /// The item type.
        #[serde(rename = "type")]
        item_type: String,
        req data: Map<String, Value> => "The item data (nested shape).",
        opt created_by: String => "The human author.",
        opt cleared_pending_id: String => "Matches a POST acknowledgement's `pending_id`.",
    }
    /// `session.input.consumed`.
    pub struct SessionInputConsumedEvent { req data: InputConsumed => "The consumed input.", }
    /// The nested payload of `session.interrupted`.
    pub struct Interrupted {
        opt requested_at: i64 => "When the interrupt was requested (Unix seconds).",
        opt response_id: String => "The interrupted turn.",
    }
    /// `session.interrupted`.
    pub struct SessionInterruptedEvent {
        opt data: Interrupted => "The nested payload.",
        opt response_id: String => "A flat response id.",
    }
    /// One viewer of a session.
    pub struct PresenceViewer {
        req user_id: String => "The viewer.",
        opt joined_at: String => "When they joined (ISO 8601).",
        def idle: bool => "Idle.",
    }
    /// `session.resource.created`.
    pub struct SessionResourceCreatedEvent { req resource: Map<String, Value> => "The resource object, as sent.", }
    /// `session.resource.deleted`.
    pub struct SessionResourceDeletedEvent {
        req resource_id: String => "The resource id.",
        opt resource_type: String => "The resource kind.",
        opt session_id: String => "The owning session.",
    }
    /// `session.changed_files.invalidated`: refetch changed files for an environment.
    pub struct SessionChangedFilesInvalidatedEvent {
        opt session_id: String => "The session.",
        opt environment_id: String => "The environment; `default` when absent.",
    }
    /// `session.terminal.activity`.
    pub struct SessionTerminalActivityEvent {
        opt session_id: String => "The session.",
        req terminal_id: String => "The terminal resource.",
    }
    /// `session.heartbeat` (stream ready on connect, then every 15 s).
    pub struct SessionHeartbeatEvent { opt server_time: String => "Server time.", }
    /// `response.output_text.delta`.
    pub struct OutputTextDeltaEvent {
        req delta: String => "The text to append.",
        opt message_id: String => "The live message (native turns).",
        opt index: u64 => "Chunk index; repeats are no-ops.",
        opt r#final: bool => "The last chunk of the message.",
        opt response_id: String => "Not sent by the current server; kept for older mocks.",
    }
    /// `response.function_call_output.delta`.
    pub struct ToolOutputDeltaEvent {
        req call_id: String => "The tool call.",
        req delta: String => "The output to append.",
        opt index: u64 => "Chunk index, when sent.",
    }
    /// `response.reasoning.started`.
    pub struct ReasoningStartedEvent { opt item_id: String => "The reasoning item, when sent.", }
    /// `response.reasoning_text.delta` and `response.reasoning_summary_text.delta`.
    pub struct ReasoningDeltaEvent {
        req delta: String => "The text to append.",
        opt item_id: String => "The reasoning item, when sent.",
        opt index: u64 => "Chunk index, when sent.",
        opt response_id: String => "Not sent by the current server; kept for older mocks.",
    }
    /// `response.output_item.done`: a persisted item, flat shape.
    pub struct OutputItemDoneEvent { req item: ConversationItem => "The committed item.", }
    /// `response.output_file.done`.
    pub struct OutputFileDoneEvent {
        req file_id: String => "The session file id.",
        opt filename: String => "File name.",
        opt content_type: String => "Media type.",
    }
    /// `response.heartbeat`.
    pub struct ResponseHeartbeatEvent {
        opt server_time: String => "Server time.",
        opt last_event_seq: i64 => "Last event sequence number.",
    }
    /// `browser.action_request`: a desktop embedded-browser action.
    pub struct BrowserActionRequestEvent {
        req action_id: String => "Action id.",
        req action: String => "Action name.",
        def args: Map<String, Value> => "Action arguments, as sent.",
    }
    /// `ui.open_file`: an ignorable UI hint.
    pub struct UiOpenFileEvent { req path: String => "The file path.", }
    /// Why a response stopped early.
    pub struct IncompleteDetails { req reason: String => "For example `user_interrupt` or `max_output_tokens`.", }
    /// The error of `response.retry` and `response.error` (`RetryErrorDetail`).
    pub struct StreamErrorDetail {
        req code: String => "Stable classifier.",
        req message: String => "Human-readable message.",
        opt detail: Map<String, Value> => "Extra detail, as sent.",
    }
    /// `response.error`.
    pub struct ErrorEvent {
        opt source: ErrorSource => "Where it failed.",
        opt tool_name: String => "The failing tool.",
        req error: StreamErrorDetail => "The error.",
    }
    /// `response.compaction.in_progress`.
    pub struct CompactionInProgressEvent { opt started_at: i64 => "Unix seconds.", }
    /// `response.compaction.completed`.
    pub struct CompactionCompletedEvent {
        opt total_tokens: u64 => "Tokens in context after compaction.",
        opt summary: String => "The summary.",
        opt summary_model: String => "The summarising model.",
    }
    /// `response.compaction.failed` (no fields).
    pub struct CompactionFailedEvent {}
    /// `response.client_task.cancel`.
    pub struct ClientTaskCancelEvent {
        req task_id: String => "The client task.",
        opt call_id: String => "The tool call it served.",
    }
    /// `turn.started`, `turn.completed` and `turn.cancelled`: lifecycle edges, never transcript items.
    pub struct TurnEvent { opt session_id: String => "The session.", }
    /// `turn.failed`.
    pub struct TurnFailedEvent {
        opt session_id: String => "The session.",
        def error: Map<String, Value> => "The error, as sent.",
    }
}

wire_structs! {
    /// `session.usage`.
    #[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
    pub struct SessionUsageEvent {
        opt conversation_id: String => "The session.",
        opt context_tokens: u64 => "Tokens in context.",
        opt context_window: u64 => "Context window.",
        opt total_cost_usd: f64 => "Cumulative cost in USD.",
        opt usage_by_model: BTreeMap<String, ModelUsage> => "Per-model usage; replaces the known map.",
        opt cost_hidden: bool => "The operator hides costs (`OMNIGENT_HIDE_COST`).",
    }
    /// Token usage of a response (`Usage`).
    #[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
    pub struct Usage {
        opt input_tokens: u64 => "Input tokens.",
        opt output_tokens: u64 => "Output tokens.",
        opt total_tokens: u64 => "Total tokens.",
        opt context_tokens: u64 => "Tokens in context after the response.",
        opt cache_read_input_tokens: u64 => "Cache-read input tokens.",
        opt cache_creation_input_tokens: u64 => "Cache-creation input tokens.",
        opt model: String => "The model.",
        opt cost_usd: f64 => "Cost in USD.",
    }
    /// A response (`ResponseObject`, or `FailedResponseObject` for failures before allocation).
    #[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
    pub struct ResponseObject {
        opt id: String => "Response id; absent only on early failures.",
        opt status: ResponseStatus => "Status.",
        opt model: String => "Model.",
        opt created_at: i64 => "Unix seconds.",
        opt completed_at: i64 => "Unix seconds.",
        def output: Vec<Value> => "Output items, as sent.",
        opt usage: Usage => "Usage.",
        opt previous_response_id: String => "The previous response in the conversation.",
        opt error: ErrorDetail => "Failure details.",
        opt incomplete_details: IncompleteDetails => "Why it stopped early.",
    }
    /// `response.created`, `queued`, `in_progress`, `completed`, `cancelled` and `incomplete`.
    #[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
    pub struct ResponseLifecycleEvent {
        opt response: ResponseObject => "The response.",
        opt response_id: String => "A flat response id.",
    }
    /// `response.failed`.
    #[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
    pub struct ResponseFailedEvent {
        opt source: ErrorSource => "Where it failed.",
        opt response: ResponseObject => "The response.",
        opt response_id: String => "A flat response id.",
    }
    /// `response.retry`.
    #[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
    pub struct RetryEvent {
        req source: ErrorSource => "`llm` or `tool`.",
        opt tool_name: String => "The retried tool.",
        req attempt: u64 => "This attempt (1-based).",
        req max_attempts: u64 => "Attempt limit.",
        req delay_seconds: f64 => "Delay before the retry.",
        req error: StreamErrorDetail => "The error being retried.",
    }
}

pub_structs! {
    /// A native plan item.
    #[derive(Debug, Clone, PartialEq, Eq, Serialize)]
    pub struct Todo {
        pub key: String => "The task's own id, else `task-<n>` by its place in the list.",
        pub content: String => "The task text.",
        pub status: TodoStatus => "The task status.",
        pub active_form: Option<String> => "Present-tense label while in progress.",
    }
}

impl JournalEntryRef {
    /// The whole entry, as the server sent it.
    #[must_use]
    pub fn to_value(&self) -> Value {
        let mut entry = self.fields.clone();
        entry.insert("id".to_owned(), Value::from(self.id.clone()));
        entry.insert("position".to_owned(), Value::from(self.position));
        if let Some(kind) = &self.kind {
            entry.insert("kind".to_owned(), Value::from(kind.clone()));
        }
        Value::Object(entry)
    }
}

impl SessionTodosEvent {
    /// The items with a string `content` and a known `status`, in order.
    #[must_use]
    pub fn valid_todos(&self) -> Vec<Todo> {
        self.todos
            .iter()
            .enumerate()
            .filter_map(|(index, todo)| {
                let content = todo.get("content")?.as_str()?.to_owned();
                let status = TodoStatus::parse(todo.get("status")?.as_str()?);
                if status.is_unknown() {
                    return None;
                }
                let active_form = todo
                    .get("activeForm")
                    .and_then(Value::as_str)
                    .map(str::to_owned);
                let key = todo
                    .get("id")
                    .and_then(Value::as_str)
                    .filter(|id| !id.is_empty())
                    .map_or_else(|| format!("task-{}", index + 1), str::to_owned);
                Some(Todo {
                    key,
                    content,
                    status,
                    active_form,
                })
            })
            .collect()
    }
}

impl InputConsumed {
    /// The consumed input as an item.
    /// # Errors
    /// The nested data does not decode as its item type.
    pub fn item(&self) -> Result<ConversationItem, DecodeError> {
        ConversationItem::from_parts(
            &self.item_id,
            &self.item_type,
            self.data.clone(),
            self.created_by.as_deref(),
        )
    }
}

impl SessionInterruptedEvent {
    /// The interrupted turn: `data.response_id`, else the flat `response_id`.
    #[must_use]
    pub fn response_id(&self) -> Option<&str> {
        self.data
            .as_ref()
            .and_then(|data| data.response_id.as_deref())
            .or(self.response_id.as_deref())
    }
}

impl SessionResourceCreatedEvent {
    /// The resource id.
    #[must_use]
    pub fn resource_id(&self) -> Option<&str> {
        self.resource.get("id").and_then(Value::as_str)
    }

    /// The owning session, when the resource names one.
    #[must_use]
    pub fn session_id(&self) -> Option<&str> {
        self.resource.get("session_id").and_then(Value::as_str)
    }
}

impl SessionChangedFilesInvalidatedEvent {
    /// The environment id, defaulting to `default`.
    #[must_use]
    pub fn environment_id(&self) -> &str {
        self.environment_id.as_deref().unwrap_or("default")
    }
}

fn response_id_of<'a>(
    response: Option<&'a ResponseObject>,
    flat: Option<&'a str>,
) -> Option<&'a str> {
    response.and_then(|r| r.id.as_deref()).or(flat)
}

impl ResponseLifecycleEvent {
    /// `response.id`, else the flat `response_id`.
    #[must_use]
    pub fn response_id(&self) -> Option<&str> {
        response_id_of(self.response.as_ref(), self.response_id.as_deref())
    }
}

impl ResponseFailedEvent {
    /// `response.id`, else the flat `response_id`.
    #[must_use]
    pub fn response_id(&self) -> Option<&str> {
        response_id_of(self.response.as_ref(), self.response_id.as_deref())
    }
}

macro_rules! stream_events {
    ( $( $variant:ident($payload:ty) = $wire:literal => $doc:literal, )+ ) => {
        /// One live stream event, by its `type`.
        #[derive(Debug, Clone, PartialEq)]
        pub enum ServerStreamEvent {
            $( #[doc = $doc] $variant($payload), )+
            /// A type this client does not know.
            Unknown {
                /// The event `type`.
                event_type: String,
                /// The whole event as sent.
                raw: Value,
            },
        }

        impl ServerStreamEvent {
            /// Every event type in the server's union.
            pub const KNOWN_TYPES: &'static [&'static str] = &[ $( $wire, )+ ];

            /// The wire `type`.
            #[must_use]
            pub fn event_type(&self) -> &str {
                match self {
                    $( Self::$variant(_) => $wire, )+
                    Self::Unknown { event_type, .. } => event_type,
                }
            }

            fn decode_known(
                event_type: &str,
                value: Value,
            ) -> Result<Result<Self, DecodeError>, Value> {
                let context = || format!("event `{event_type}`");
                Ok(match event_type {
                    $( $wire => decode_as::<$payload>(value, context).map(Self::$variant), )+
                    _ => return Err(value),
                })
            }

            fn serialize_payload<S: Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
                let payload = match self {
                    $( Self::$variant(payload) => serde_json::to_value(payload), )+
                    Self::Unknown { raw, .. } => return raw.serialize(serializer),
                }
                .map_err(S::Error::custom)?;
                let fields = serialized_object(payload, "event payload")?;
                let mut map = serializer.serialize_map(Some(fields.len() + 1))?;
                map.serialize_entry("type", self.event_type())?;
                for (key, value) in &fields {
                    map.serialize_entry(key, value)?;
                }
                map.end()
            }
        }
    };
}

stream_events! {
    SessionStatus(SessionStatusEvent) = "session.status" => "`session.status`.",
    SessionBackgroundTasks(SessionBackgroundTasksEvent) = "session.background_tasks" => "`session.background_tasks`.",
    SessionUsage(SessionUsageEvent) = "session.usage" => "`session.usage`.",
    SessionGoalUpdated(SessionGoalEvent) = "session.goal.updated" => "The native session goal changed.",
    SessionModel(SessionModelEvent) = "session.model" => "`session.model`.",
    SessionTitle(SessionTitleEvent) = "session.title" => "`session.title`.",
    SessionReasoningEffort(SessionReasoningEffortEvent) = "session.reasoning_effort" => "`session.reasoning_effort`.",
    SessionNativeReasoningEffort(SessionReasoningEffortEvent) = "session.native_reasoning_effort" => "Effective reasoning effort from the running terminal.",
    SessionCollaborationMode(SessionCollaborationModeEvent) = "session.collaboration_mode" => "`session.collaboration_mode`.",
    SessionPermissionMode(SessionPermissionModeEvent) = "session.permission_mode" => "`session.permission_mode`.",
    SessionCodexApprovalMode(SessionCodexApprovalModeEvent) = "session.codex_approval_mode" => "`session.codex_approval_mode`.",
    SessionAgentChanged(SessionAgentChangedEvent) = "session.agent_changed" => "`session.agent_changed`.",
    SessionTodos(SessionTodosEvent) = "session.todos" => "`session.todos`.",
    SessionTerminalPending(SessionTerminalPendingEvent) = "session.terminal_pending" => "`session.terminal_pending`.",
    SessionSandboxStatus(SessionSandboxStatusEvent) = "session.sandbox_status" => "`session.sandbox_status`.",
    SessionMcpStartup(SessionMcpStartupEvent) = "session.mcp_startup" => "`session.mcp_startup`.",
    SessionModelOptions(SessionModelOptionsEvent) = "session.model_options" => "`session.model_options`.",
    SessionInputConsumed(SessionInputConsumedEvent) = "session.input.consumed" => "`session.input.consumed`.",
    SessionInterrupted(SessionInterruptedEvent) = "session.interrupted" => "`session.interrupted`.",
    SessionCreated(SessionCreatedEvent) = "session.created" => "`session.created`.",
    SessionSuperseded(SessionSupersededEvent) = "session.superseded" => "`session.superseded`.",
    SessionBtwSidechat(SessionBtwSidechatEvent) = "session.btw_sidechat" => "`session.btw_sidechat`.",
    SessionPresence(SessionPresenceEvent) = "session.presence" => "`session.presence`.",
    SessionResourceCreated(SessionResourceCreatedEvent) = "session.resource.created" => "`session.resource.created`.",
    SessionResourceDeleted(SessionResourceDeletedEvent) = "session.resource.deleted" => "`session.resource.deleted`.",
    SessionChildSessionUpdated(SessionChildSessionUpdatedEvent) = "session.child_session.updated" => "`session.child_session.updated`.",
    SessionChangedFilesInvalidated(SessionChangedFilesInvalidatedEvent) = "session.changed_files.invalidated" => "`session.changed_files.invalidated`.",
    SessionTerminalActivity(SessionTerminalActivityEvent) = "session.terminal.activity" => "`session.terminal.activity`.",
    SessionJournalAppended(SessionJournalAppendedEvent) = "session.journal.appended" => "`session.journal.appended`.",
    OutputTextDelta(OutputTextDeltaEvent) = "response.output_text.delta" => "`response.output_text.delta`.",
    ToolOutputDelta(ToolOutputDeltaEvent) = "response.function_call_output.delta" => "`response.function_call_output.delta`.",
    ReasoningStarted(ReasoningStartedEvent) = "response.reasoning.started" => "`response.reasoning.started`.",
    ReasoningTextDelta(ReasoningDeltaEvent) = "response.reasoning_text.delta" => "`response.reasoning_text.delta`.",
    ReasoningSummaryTextDelta(ReasoningDeltaEvent) = "response.reasoning_summary_text.delta" => "`response.reasoning_summary_text.delta`.",
    OutputItemDone(OutputItemDoneEvent) = "response.output_item.done" => "`response.output_item.done`.",
    OutputFileDone(OutputFileDoneEvent) = "response.output_file.done" => "`response.output_file.done`.",
    ResponseHeartbeat(ResponseHeartbeatEvent) = "response.heartbeat" => "`response.heartbeat`.",
    SessionHeartbeat(SessionHeartbeatEvent) = "session.heartbeat" => "`session.heartbeat`.",
    ElicitationRequest(ElicitationRequest) = "response.elicitation_request" => "`response.elicitation_request`.",
    ElicitationResolved(ElicitationResolved) = "response.elicitation_resolved" => "`response.elicitation_resolved`.",
    BrowserActionRequest(BrowserActionRequestEvent) = "browser.action_request" => "`browser.action_request`.",
    BrowserDevtoolsRequest(BrowserActionRequestEvent) = "browser.devtools_request" => "`browser.devtools_request`.",
    UiOpenFile(UiOpenFileEvent) = "ui.open_file" => "`ui.open_file`.",
    PolicyDenied(PolicyDeniedEvent) = "response.policy_denied" => "`response.policy_denied`.",
    ResponseCreated(ResponseLifecycleEvent) = "response.created" => "`response.created`.",
    ResponseQueued(ResponseLifecycleEvent) = "response.queued" => "`response.queued`.",
    ResponseInProgress(ResponseLifecycleEvent) = "response.in_progress" => "`response.in_progress`.",
    ResponseCompleted(ResponseLifecycleEvent) = "response.completed" => "`response.completed`.",
    ResponseFailed(ResponseFailedEvent) = "response.failed" => "`response.failed`.",
    ResponseCancelled(ResponseLifecycleEvent) = "response.cancelled" => "`response.cancelled`.",
    ResponseIncomplete(ResponseLifecycleEvent) = "response.incomplete" => "`response.incomplete`.",
    Retry(RetryEvent) = "response.retry" => "`response.retry`.",
    Error(ErrorEvent) = "response.error" => "`response.error`.",
    CompactionInProgress(CompactionInProgressEvent) = "response.compaction.in_progress" => "`response.compaction.in_progress`.",
    CompactionCompleted(CompactionCompletedEvent) = "response.compaction.completed" => "`response.compaction.completed`.",
    CompactionFailed(CompactionFailedEvent) = "response.compaction.failed" => "`response.compaction.failed`.",
    ClientTaskCancel(ClientTaskCancelEvent) = "response.client_task.cancel" => "`response.client_task.cancel`.",
    TurnStarted(TurnEvent) = "turn.started" => "`turn.started`.",
    TurnCompleted(TurnEvent) = "turn.completed" => "`turn.completed`.",
    TurnFailed(TurnFailedEvent) = "turn.failed" => "`turn.failed`.",
    TurnCancelled(TurnEvent) = "turn.cancelled" => "`turn.cancelled`.",
}

impl ServerStreamEvent {
    /// True for a type this client does not know.
    #[must_use]
    pub const fn is_unknown(&self) -> bool {
        matches!(self, Self::Unknown { .. })
    }

    /// For an unknown event, its sanitised, bounded display text.
    #[must_use]
    pub fn unknown_display_text(&self) -> Option<String> {
        match self {
            Self::Unknown { raw, .. } => Some(display::safe_display_text(raw)),
            _ => None,
        }
    }
}

impl FromWire for ServerStreamEvent {
    fn from_value(value: Value) -> Result<Self, DecodeError> {
        let Value::Object(fields) = &value else {
            return Err(DecodeError::NotAnObject {
                context: "event".to_owned(),
            });
        };
        let event_type = match fields.get("type") {
            Some(Value::String(event_type)) if !event_type.is_empty() => event_type.clone(),
            _ => return Err(DecodeError::missing("event", "type")),
        };
        Self::decode_known(&event_type, value)
            .unwrap_or_else(|raw| Ok(Self::Unknown { event_type, raw }))
    }
}

impl<'de> Deserialize<'de> for ServerStreamEvent {
    fn deserialize<D: Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        Self::from_value(Value::deserialize(deserializer)?).map_err(serde::de::Error::custom)
    }
}

impl Serialize for ServerStreamEvent {
    fn serialize<S: Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        self.serialize_payload(serializer)
    }
}

#[cfg(test)]
#[path = "events_tests.rs"]
mod tests;
