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
    pub enum CodexApprovalMode {
        AskForApproval = "ask-for-approval", ApproveForMe = "approve-for-me",
        FullAccess = "full-access", ReadOnly = "read-only",
    }
    pub enum SupersededReason { Clear = "clear" }
    pub enum ResponseStatus {
        Queued = "queued", InProgress = "in_progress", Completed = "completed",
        Failed = "failed", Cancelled = "cancelled", Incomplete = "incomplete",
    }
    pub enum TodoStatus {
        Pending = "pending", InProgress = "in_progress", Completed = "completed",
    }
}

macro_rules! session_eq_events {
    ($( pub struct $name:ident { $($body:tt)* } )+) => {
        $($crate::wire_enum::wire_struct! {
            #[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
            pub struct $name { opt conversation_id: String, $($body)* }
        })+
    };
}

session_eq_events! {
    pub struct SessionStatusEvent {
        req status: SessionStatus, opt { response_id: String, error: ErrorDetail },
        tri { background_task_count: u64, background_tasks: Vec<BackgroundTaskInfo> },
        opt blocked_on: String,
    }
    pub struct SessionBackgroundTasksEvent {
        req background_task_count: u64, def background_tasks: Vec<BackgroundTaskInfo>,
    }
    pub struct SessionJournalAppendedEvent { req entry: JournalEntryRef }
    pub struct SessionModelEvent { tri model: String }
    pub struct SessionTitleEvent { req title: String }
    pub struct SessionReasoningEffortEvent {
        tri { reasoning_effort: String, reported_reasoning_effort: crate::sessions::NativeReasoningEffort },
    }
    pub struct SessionCollaborationModeEvent { req mode: String }
    pub struct SessionPermissionModeEvent { req permission_mode: String }
    pub struct SessionCodexApprovalModeEvent { req approval_mode: CodexApprovalMode }
    pub struct SessionAgentChangedEvent { req { agent_id: String, agent_name: String } }
    pub struct SessionTodosEvent { req todos: Vec<Value> }
    pub struct SessionTerminalPendingEvent { req pending: bool }
    pub struct SessionSandboxStatusEvent {
        req stage: SandboxStage, opt { error: String, provider: String, details: String },
    }
    pub struct SessionMcpStartupEvent { req servers: BTreeMap<String, McpServerStartup> }
    pub struct SessionModelOptionsEvent {}
    pub struct SessionCreatedEvent {
        req child_session_id: String, opt { agent_id: String, parent_session_id: String },
    }
    pub struct SessionSupersededEvent {
        req target_conversation_id: String, opt reason: SupersededReason,
    }
    pub struct SessionBtwSidechatEvent {
        req { question: String, answer: String }, def truncated: bool,
    }
    pub struct SessionPresenceEvent { req viewers: Vec<PresenceViewer> }
    pub struct SessionChildSessionUpdatedEvent {
        req { child_session_id: String, child: Map<String, Value> },
    }
    pub struct PolicyDeniedEvent { def { reason: String, phase: String } }
}

eq_structs! {
    pub struct JournalEntryRef {
        req { id: String, position: u64 }, opt kind: String,
        #[serde(flatten)] fields: Map<String, Value>,
    }
    pub struct SessionGoalEvent {
        req conversation_id: String,
        #[serde(flatten)] observation: crate::goal::SessionGoalObservation,
    }
    pub struct InputConsumed {
        req item_id: String, #[serde(rename = "type")] item_type: String,
        req data: Map<String, Value>, opt { created_by: String, cleared_pending_id: String },
    }
    pub struct SessionInputConsumedEvent { req data: InputConsumed }
    pub struct Interrupted { opt { requested_at: i64, response_id: String } }
    pub struct SessionInterruptedEvent { opt { data: Interrupted, response_id: String } }
    pub struct PresenceViewer { req user_id: String, opt joined_at: String, def idle: bool }
    pub struct SessionResourceCreatedEvent { req resource: Map<String, Value> }
    pub struct SessionResourceDeletedEvent {
        req resource_id: String, opt { resource_type: String, session_id: String },
    }
    pub struct SessionChangedFilesInvalidatedEvent { opt { session_id: String, environment_id: String } }
    pub struct SessionTerminalActivityEvent { opt session_id: String, req terminal_id: String }
    pub struct SessionHeartbeatEvent { opt server_time: String }
    pub struct OutputTextDeltaEvent {
        req delta: String,
        opt { message_id: String, index: u64, r#final: bool, response_id: String },
    }
    pub struct ToolOutputDeltaEvent { req { call_id: String, delta: String }, opt index: u64 }
    pub struct ReasoningStartedEvent { opt item_id: String }
    pub struct ReasoningDeltaEvent {
        req delta: String, opt { item_id: String, index: u64, response_id: String },
    }
    pub struct OutputItemDoneEvent { req item: ConversationItem }
    pub struct OutputFileDoneEvent {
        req file_id: String, opt { filename: String, content_type: String },
    }
    pub struct ResponseHeartbeatEvent { opt { server_time: String, last_event_seq: i64 } }
    pub struct BrowserActionRequestEvent {
        req { action_id: String, action: String }, def args: Map<String, Value>,
    }
    pub struct UiOpenFileEvent { req path: String }
    pub struct IncompleteDetails { req reason: String }
    pub struct StreamErrorDetail {
        req { code: String, message: String }, opt detail: Map<String, Value>,
    }
    pub struct ErrorEvent {
        opt { source: ErrorSource, tool_name: String }, req error: StreamErrorDetail,
    }
    pub struct CompactionInProgressEvent { opt started_at: i64 }
    pub struct CompactionCompletedEvent {
        opt { total_tokens: u64, summary: String, summary_model: String },
    }
    pub struct CompactionFailedEvent {}
    pub struct ClientTaskCancelEvent { req task_id: String, opt call_id: String }
    pub struct TurnEvent { opt session_id: String }
    pub struct TurnFailedEvent { opt session_id: String, def error: Map<String, Value> }
}

wire_structs! {
    pub struct SessionUsageEvent {
        opt {
            conversation_id: String, context_tokens: u64, context_window: u64,
            total_cost_usd: f64, usage_by_model: BTreeMap<String, ModelUsage>, cost_hidden: bool,
        },
    }
    #[derive(Default)]
    pub struct Usage {
        opt {
            input_tokens: u64, output_tokens: u64, total_tokens: u64, context_tokens: u64,
            cache_read_input_tokens: u64, cache_creation_input_tokens: u64,
            model: String, cost_usd: f64,
        },
    }
    pub struct ResponseObject {
        opt { id: String, status: ResponseStatus, model: String, created_at: i64, completed_at: i64 },
        def output: Vec<Value>,
        opt { usage: Usage, previous_response_id: String, error: ErrorDetail, incomplete_details: IncompleteDetails },
    }
    pub struct ResponseLifecycleEvent { opt { response: ResponseObject, response_id: String } }
    pub struct ResponseFailedEvent {
        opt { source: ErrorSource, response: ResponseObject, response_id: String },
    }
    pub struct RetryEvent {
        req source: ErrorSource, opt tool_name: String,
        req { attempt: u64, max_attempts: u64, delay_seconds: f64, error: StreamErrorDetail },
    }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Serialize)]
    pub struct Todo { key: String, content: String, status: TodoStatus, active_form: Option<String> }
}

impl JournalEntryRef {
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
    #[must_use]
    pub fn response_id(&self) -> Option<&str> {
        self.data
            .as_ref()
            .and_then(|d| d.response_id.as_deref())
            .or(self.response_id.as_deref())
    }
}

impl SessionResourceCreatedEvent {
    #[must_use]
    pub fn resource_id(&self) -> Option<&str> {
        self.resource.get("id").and_then(Value::as_str)
    }
    #[must_use]
    pub fn session_id(&self) -> Option<&str> {
        self.resource.get("session_id").and_then(Value::as_str)
    }
}

impl SessionChangedFilesInvalidatedEvent {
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
    #[must_use]
    pub fn response_id(&self) -> Option<&str> {
        response_id_of(self.response.as_ref(), self.response_id.as_deref())
    }
}

impl ResponseFailedEvent {
    #[must_use]
    pub fn response_id(&self) -> Option<&str> {
        response_id_of(self.response.as_ref(), self.response_id.as_deref())
    }
}

macro_rules! stream_events {
    ($( $variant:ident($payload:ty) = $wire:literal ),+ $(,)?) => {
        #[derive(Debug, Clone, PartialEq)]
        pub enum ServerStreamEvent {
            $( $variant($payload), )+
            Unknown { event_type: String, raw: Value },
        }

        impl ServerStreamEvent {
            pub const KNOWN_TYPES: &'static [&'static str] = &[ $( $wire, )+ ];

            #[must_use]
            pub fn event_type(&self) -> &str {
                match self {
                    $( Self::$variant(_) => $wire, )+
                    Self::Unknown { event_type, .. } => event_type,
                }
            }

            fn decode_known(event_type: &str, value: Value) -> Result<Result<Self, DecodeError>, Value> {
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
    SessionStatus(SessionStatusEvent) = "session.status",
    SessionBackgroundTasks(SessionBackgroundTasksEvent) = "session.background_tasks",
    SessionUsage(SessionUsageEvent) = "session.usage",
    SessionGoalUpdated(SessionGoalEvent) = "session.goal.updated",
    SessionModel(SessionModelEvent) = "session.model",
    SessionTitle(SessionTitleEvent) = "session.title",
    SessionReasoningEffort(SessionReasoningEffortEvent) = "session.reasoning_effort",
    SessionNativeReasoningEffort(SessionReasoningEffortEvent) = "session.native_reasoning_effort",
    SessionCollaborationMode(SessionCollaborationModeEvent) = "session.collaboration_mode",
    SessionPermissionMode(SessionPermissionModeEvent) = "session.permission_mode",
    SessionCodexApprovalMode(SessionCodexApprovalModeEvent) = "session.codex_approval_mode",
    SessionAgentChanged(SessionAgentChangedEvent) = "session.agent_changed",
    SessionTodos(SessionTodosEvent) = "session.todos",
    SessionTerminalPending(SessionTerminalPendingEvent) = "session.terminal_pending",
    SessionSandboxStatus(SessionSandboxStatusEvent) = "session.sandbox_status",
    SessionMcpStartup(SessionMcpStartupEvent) = "session.mcp_startup",
    SessionModelOptions(SessionModelOptionsEvent) = "session.model_options",
    SessionInputConsumed(SessionInputConsumedEvent) = "session.input.consumed",
    SessionInterrupted(SessionInterruptedEvent) = "session.interrupted",
    SessionCreated(SessionCreatedEvent) = "session.created",
    SessionSuperseded(SessionSupersededEvent) = "session.superseded",
    SessionBtwSidechat(SessionBtwSidechatEvent) = "session.btw_sidechat",
    SessionPresence(SessionPresenceEvent) = "session.presence",
    SessionResourceCreated(SessionResourceCreatedEvent) = "session.resource.created",
    SessionResourceDeleted(SessionResourceDeletedEvent) = "session.resource.deleted",
    SessionChildSessionUpdated(SessionChildSessionUpdatedEvent) = "session.child_session.updated",
    SessionChangedFilesInvalidated(SessionChangedFilesInvalidatedEvent) = "session.changed_files.invalidated",
    SessionTerminalActivity(SessionTerminalActivityEvent) = "session.terminal.activity",
    SessionJournalAppended(SessionJournalAppendedEvent) = "session.journal.appended",
    OutputTextDelta(OutputTextDeltaEvent) = "response.output_text.delta",
    ToolOutputDelta(ToolOutputDeltaEvent) = "response.function_call_output.delta",
    ReasoningStarted(ReasoningStartedEvent) = "response.reasoning.started",
    ReasoningTextDelta(ReasoningDeltaEvent) = "response.reasoning_text.delta",
    ReasoningSummaryTextDelta(ReasoningDeltaEvent) = "response.reasoning_summary_text.delta",
    OutputItemDone(OutputItemDoneEvent) = "response.output_item.done",
    OutputFileDone(OutputFileDoneEvent) = "response.output_file.done",
    ResponseHeartbeat(ResponseHeartbeatEvent) = "response.heartbeat",
    SessionHeartbeat(SessionHeartbeatEvent) = "session.heartbeat",
    ElicitationRequest(ElicitationRequest) = "response.elicitation_request",
    ElicitationResolved(ElicitationResolved) = "response.elicitation_resolved",
    BrowserActionRequest(BrowserActionRequestEvent) = "browser.action_request",
    BrowserDevtoolsRequest(BrowserActionRequestEvent) = "browser.devtools_request",
    UiOpenFile(UiOpenFileEvent) = "ui.open_file",
    PolicyDenied(PolicyDeniedEvent) = "response.policy_denied",
    ResponseCreated(ResponseLifecycleEvent) = "response.created",
    ResponseQueued(ResponseLifecycleEvent) = "response.queued",
    ResponseInProgress(ResponseLifecycleEvent) = "response.in_progress",
    ResponseCompleted(ResponseLifecycleEvent) = "response.completed",
    ResponseFailed(ResponseFailedEvent) = "response.failed",
    ResponseCancelled(ResponseLifecycleEvent) = "response.cancelled",
    ResponseIncomplete(ResponseLifecycleEvent) = "response.incomplete",
    Retry(RetryEvent) = "response.retry",
    Error(ErrorEvent) = "response.error",
    CompactionInProgress(CompactionInProgressEvent) = "response.compaction.in_progress",
    CompactionCompleted(CompactionCompletedEvent) = "response.compaction.completed",
    CompactionFailed(CompactionFailedEvent) = "response.compaction.failed",
    ClientTaskCancel(ClientTaskCancelEvent) = "response.client_task.cancel",
    TurnStarted(TurnEvent) = "turn.started",
    TurnCompleted(TurnEvent) = "turn.completed",
    TurnFailed(TurnFailedEvent) = "turn.failed",
    TurnCancelled(TurnEvent) = "turn.cancelled",
}

impl ServerStreamEvent {
    #[must_use]
    pub const fn is_unknown(&self) -> bool {
        matches!(self, Self::Unknown { .. })
    }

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
