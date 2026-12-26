//! Transcript rows, session journal tasks, and session tools (side chats, plan mode, goals, MCP).

use std::collections::BTreeSet;

pub use omnigent_core::agent_info::AgentInfo;
pub use omnigent_core::execution_logs::{
    RawItem as RawSessionItem, RawItemsPage as RawSessionItemsPage,
};
pub use omnigent_core::recovery::FailureRecovery;
use omnigent_core::reducer as core;
pub use omnigent_core::reducer::{
    ActivityKind, Attachment, AttachmentKind, DetailSection, EventSection, ReportedValue, RowRole,
    TurnStatus,
};
pub use omnigent_core::session_journal::tasks::{NativeTask, NativeTaskStatus, StepState};
pub use omnigent_core::session_journal::view::{
    TaskAction, TaskCount, TaskDetail, TaskHistoryEntry, TaskRow, TasksContext, TasksView,
};
use omnigent_core::session_journal::{self as journal, view};
pub use omnigent_core::session_journal::{GraphRevision, JournalEntry, PlanStep, StepStatus};
use omnigent_core::session_mcp as mcp_core;
pub use omnigent_core::session_mcp::{
    McpAccount, McpLive as McpLiveState, McpPanel, McpPanelRow, McpSignIn,
};
use omnigent_core::session_tools as tools;
pub use omnigent_core::session_tools::GoalControl;
pub use omnigent_core::stream_log::StreamLogEntry as StreamLogEvent;
pub use omnigent_protocol::goal::{SessionGoal, SessionGoalObservation};
pub use omnigent_protocol::question_reply::QuestionReply;
pub use omnigent_protocol::sessions::StartupDelivery;

use crate::client::ClientCore;
use crate::creation::{FirstMessage, SandboxLaunch, SandboxProfileName};
use crate::errors::{CoreError, core_error};
use crate::macros::{enum_from, export_fns, ffi_enums, ffi_records, session_methods, struct_from};

ffi_records! {
    pub struct Activity {
        kind: ActivityKind, title: String, summary: String, status: Option<String>,
        details: Vec<DetailSection>, is_failure: bool, recovery: Option<FailureRecovery>,
    }
    pub struct Row {
        id: String, role: RowRole, text: String, is_streaming: bool, activity: Option<Activity>,
        attachments: Vec<Attachment>, call_id: Option<String>, response_id: Option<String>,
        interrupted: bool, author: Option<String>, agent: Option<String>, created_at: Option<i64>,
        is_ephemeral: bool, is_activity_only: bool, ?origin_session_id: Option<String>,
        ?question_replies: Vec<QuestionReply>, ?startup_delivery: Option<StartupDelivery>,
    }
    [Clone, PartialEq, Eq]
    pub struct ModelOption {
        id: String, model: Option<String>, display_name: Option<String>,
        default_reasoning_effort: Option<String>, supported_reasoning_efforts: Vec<String>,
        is_default: bool, hidden: bool,
    }
    [Clone, PartialEq, Eq]
    pub struct SessionSettings {
        agent_id: Option<String>, harness: Option<String>, wrapper: Option<String>,
        model_override: ReportedValue, base_model: Option<String>, reasoning_effort: ReportedValue,
        #[uniffi(default = None)] reported_reasoning_effort: Option<ReportedValue>,
        model_options: Vec<ModelOption>, host_id: Option<String>, host_online: Option<bool>,
        runner_online: Option<bool>, runner_bound: Option<bool>, host_resumable: Option<bool>,
        parent_id: Option<String>, side_chat_source_id: Option<String>,
        routing_mode: Option<String>, ?side_chat_allowed: Option<bool>,
        ?sandbox_profile: Option<SandboxProfileName>, ?is_side_chat: bool, ?closed: bool,
    }
    [Clone, PartialEq, Eq]
    pub struct SessionHeader {
        ?goal_observation: Option<SessionGoalObservation>,
        id: String, title: String, status: TurnStatus, read_only: bool, archived: bool,
        ?workspace_files_allowed: Option<bool>, permission_level: Option<i64>,
        failure_message: Option<String>, settings: Option<SessionSettings>,
        ?is_placeholder: bool, ?sandbox_launch: Option<SandboxLaunch>,
    }
    [Clone, PartialEq, Eq]
    pub struct TranscriptChange {
        rows: Vec<RowOp>, header: Option<SessionHeader>, sections: Option<Vec<EventSection>>,
    }
    [Clone, PartialEq, Eq]
    pub struct SideChatStart { draft: String, delivery: SideChatDelivery }
    [Clone, PartialEq, Eq]
    pub struct CreatedSideChat { session_id: String, first_message: FirstMessage }
}

ffi_enums! {
    pub enum RowOp { Insert { index: u32, row: Row }, Update { index: u32, row: Row }, Remove { id: String } }
    [Clone, Copy, PartialEq, Eq]
    pub enum SideChatDelivery { ForkThenSend, SendToParent }
    pub enum StartedSideChat { Created { side_chat: CreatedSideChat }, AwaitingFork }
}

struct_from! {
    core::Activity => Activity {
        same: [kind, title, summary, status, details],
        pre(a): { is_failure: a.is_failure(), recovery: a.recovery() },
    };
    core::Row => Row {
        same: [
            id, role, text, is_streaming, attachments, call_id, response_id, interrupted,
            author, agent, created_at, origin_session_id, startup_delivery, question_replies,
        ],
        opt_into: [activity],
        pre(r): { is_ephemeral: r.is_ephemeral(), is_activity_only: r.is_activity_only() },
    };
    omnigent_protocol::sessions::NativeModelOption => ModelOption {
        same: [id, model, display_name, default_reasoning_effort],
        set(o): {
            supported_reasoning_efforts: o.supported_reasoning_efforts.into_iter().map(|e| e.reasoning_effort).collect(),
            is_default: o.is_default.unwrap_or(false),
            hidden: o.hidden.unwrap_or(false),
        },
    };
    core::SessionSettings => SessionSettings {
        same: [
            agent_id, harness, wrapper, model_override, base_model, reasoning_effort,
            reported_reasoning_effort, host_id, host_online, runner_online, runner_bound,
            host_resumable, parent_id, side_chat_source_id, routing_mode, side_chat_allowed,
            sandbox_profile, is_side_chat, closed,
        ],
        vec_into: [model_options],
    };
    core::SessionHeader => SessionHeader {
        same: [goal_observation, id, title, status, read_only, archived, permission_level, failure_message, sandbox_launch],
        opt_into: [settings],
        set(h): {
            workspace_files_allowed: h.workspace_file_access.map(|a| a.editor || a.shared),
            is_placeholder: h.metadata_revision.is_none(),
        },
    };
    tools::SideChatStart => SideChatStart { same: [draft], into: [delivery] };
    tools::CreatedSideChat => CreatedSideChat { same: [session_id], into: [first_message] };
}

enum_from! {
    core::RowOp => RowOp {
        S::Insert { index, row } => Self::Insert { index, row: row.into() },
        S::Update { index, row } => Self::Update { index, row: row.into() },
        S::Remove { id } => Self::Remove { id },
    };
    tools::SideChatDelivery => SideChatDelivery {
        S::ForkThenSend => Self::ForkThenSend,
        S::SendToParent { .. } => Self::SendToParent,
    };
    tools::StartedSideChat => StartedSideChat {
        unit: [AwaitingFork],
        S::Created(created) => Self::Created { side_chat: created.into() },
    };
}

impl TranscriptChange {
    pub(crate) fn from_changes(changes: &core::ChangeSet) -> Option<Self> {
        (!changes.rows.is_empty() || changes.header.is_some() || changes.sections.is_some()).then(
            || Self {
                rows: changes.rows.iter().cloned().map(Into::into).collect(),
                header: changes.header.clone().map(Into::into),
                sections: changes.sections.clone(),
            },
        )
    }
}

export_fns! {
    fn apply_row_ops(rows: Vec<Row>, ops: Vec<RowOp>) -> Result<Vec<Row>, CoreError> => {
        let mut rows = rows;
        for op in ops {
            match op {
                RowOp::Insert { index, row } => {
                    let at = usize::try_from(index).unwrap_or(usize::MAX);
                    if at > rows.len() {
                        return Err(core_error(core::RowOpError::OutOfBounds { index, len: rows.len() }));
                    }
                    rows.insert(at, row);
                }
                RowOp::Update { index, row } => {
                    let (len, at) = (rows.len(), usize::try_from(index).unwrap_or(usize::MAX));
                    let slot = rows.get_mut(at).ok_or_else(|| core_error(core::RowOpError::OutOfBounds { index, len }))?;
                    if slot.id != row.id {
                        return Err(core_error(core::RowOpError::IdMismatch { index, expected: row.id, found: slot.id.clone() }));
                    }
                    *slot = row;
                }
                RowOp::Remove { id } => {
                    let at = rows.iter().position(|r| r.id == id).ok_or_else(|| core_error(core::RowOpError::MissingRow { id }))?;
                    rows.remove(at);
                }
            }
        }
        Ok(rows)
    };
    fn tasks_view(entries: Vec<JournalEntry>, native_tasks: Vec<NativeTask>, native_markers: Vec<String>, context: TasksContext) -> TasksView => {
        let markers: BTreeSet<_> = native_markers.into_iter().collect();
        view::tasks_view(&entries, &native_tasks, &markers, context)
    };
    fn merge_journal_entries(entries: Vec<JournalEntry>, added: Vec<JournalEntry>) -> Vec<JournalEntry>
        => journal::merge_journal_entries(&[&entries, &added]);
    fn side_chat_start(harness: Option<String>, quote: Option<String>) -> SideChatStart
        => tools::side_chat_start(harness.as_deref(), quote.as_deref()).into();
    fn message_forks_side_chat(harness: Option<String>, text: String) -> bool => tools::message_forks_side_chat(harness.as_deref(), &text);
    fn offers_side_chat(harness: Option<String>, side_chat_allowed: Option<bool>, permission_level: Option<i64>) -> bool
        => tools::offers_side_chat(harness.as_deref(), side_chat_allowed, permission_level);
    fn codex_plan_mode(wrapper: Option<String>, collaboration_mode: Option<String>) -> Option<bool>
        => tools::codex_plan_mode(wrapper.as_deref(), collaboration_mode.as_deref());
    fn goal_control(wrapper: Option<String>, harness: Option<String>, agent_name: Option<String>, parent_id: Option<String>) -> Option<GoalControl>
        => tools::goal_control(wrapper.as_deref(), harness.as_deref(), agent_name.as_deref(), parent_id.as_deref());
}

session_methods! {
    fwd export_transcript(session_id: String = r) -> String;
    fwd agent_info(session_id: String = r, agent_id: String = r) -> AgentInfo;
    fwd recover_turn(session_id: String = r, recovery: FailureRecovery) -> bool;
    fwd raw_session_items(session_id: String = r, after: Option<String> = d) -> RawSessionItemsPage;
    fn session_stream_log(session_id: String, after: Option<u64>) -> Vec<StreamLogEvent> => |s| s.stream_log(&session_id, after);
    fwd session_journal(session_id: String = r) -> Vec<JournalEntry>;
    fwd session_journal_since(session_id: String = r, after_id: String = r) -> Option<Vec<JournalEntry>>;
    fwd list_side_chats(session_id: String = r) -> Vec<String>;
    async fn start_side_chat(session_id: String, harness: Option<String>, text: String, model_override: Option<String>, reasoning_effort: Option<String>) -> StartedSideChat => into |s| async move {
        s.start_side_chat(&session_id, harness.as_deref(), &text, &tools::SideChatConfig { model_override, reasoning_effort }).await
    };
    fwd set_plan_mode(session_id: String = r, on: bool) -> bool;
    fwd refresh_session_goal(session_id: String = r, strict: bool) -> Option<SessionGoal>;
    fwd set_session_goal(session_id: String = r, objective: String = r, token_budget: Option<u64>, active: Option<bool>) -> Option<SessionGoal>;
    fwd set_session_goal_active(session_id: String = r, active: bool) -> Option<SessionGoal>;
    fwd clear_session_goal(session_id: String = r) -> bool;
    async fn session_mcp_panel(session_id: String, agent_id: Option<String>, harness: Option<String>, host_id: Option<String>) -> McpPanel => |s| async move {
        s.session_mcp_panel(mcp_core::McpPanelSession {
            session_id: &session_id, agent_id: agent_id.as_deref(), harness: harness.as_deref(), host_id: host_id.as_deref(),
        }).await
    };
    fwd dismiss_quick_answer(session_id: String = r) -> ();
    fwd reconnect_live_mcp_server(session_id: String = r, name: String = r) -> Option<String>;
}
