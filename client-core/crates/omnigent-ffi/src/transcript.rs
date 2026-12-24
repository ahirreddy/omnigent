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
pub use omnigent_core::session_journal::view::{TaskAction, TaskDetail, TasksContext};
use omnigent_core::session_journal::{self as journal, messages as journal_messages, view};
pub use omnigent_core::session_journal::{GraphRevision, JournalEntry, PlanStep, StepStatus};
use omnigent_core::session_mcp as mcp_core;
pub use omnigent_core::session_mcp::{
    McpAccount, McpLive as McpLiveState, McpPanel, McpPanelRow, McpSignIn,
};
use omnigent_core::session_tools as tools;
pub use omnigent_core::session_tools::GoalControl;
pub use omnigent_core::stream_log::StreamLogEntry as StreamLogEvent;
pub use omnigent_protocol::question_reply::QuestionReply;
pub use omnigent_protocol::sessions::StartupDelivery;

use crate::client::ClientCore;
use crate::creation::{FirstMessage, SandboxLaunch, SandboxProfileName};
use crate::errors::{CoreError, core_error};
use crate::macros::{export_fns, ffi_records, map_struct, session_methods, struct_from};

ffi_records! {
    /// Typed presentation of a non-text transcript row.
    pub struct Activity {
        kind: ActivityKind, title: String, summary: String, status: Option<String>,
        details: Vec<DetailSection>, is_failure: bool, recovery: Option<FailureRecovery>,
    }
    /// One transcript or activity row keyed by a stable id.
    pub struct Row {
        id: String, role: RowRole, text: String, is_streaming: bool, activity: Option<Activity>,
        attachments: Vec<Attachment>, call_id: Option<String>, response_id: Option<String>,
        interrupted: bool, author: Option<String>, agent: Option<String>, created_at: Option<i64>,
        is_ephemeral: bool, is_activity_only: bool,
        #[uniffi(default)] origin_session_id: Option<String>,
        #[uniffi(default)] question_replies: Vec<QuestionReply>,
        #[uniffi(default)] startup_delivery: Option<StartupDelivery>,
    }
    /// One native model-picker row.
    [Clone, PartialEq, Eq]
    pub struct ModelOption {
        id: String, model: Option<String>, display_name: Option<String>,
        default_reasoning_effort: Option<String>, supported_reasoning_efforts: Vec<String>,
        is_default: bool, hidden: bool,
    }
    /// Session harness, model, and execution settings as last reported.
    [Clone, PartialEq, Eq]
    pub struct SessionSettings {
        agent_id: Option<String>, harness: Option<String>, wrapper: Option<String>,
        model_override: ReportedValue, base_model: Option<String>,
        reasoning_effort: ReportedValue,
        #[uniffi(default = None)] reported_reasoning_effort: Option<ReportedValue>,
        model_options: Vec<ModelOption>, host_id: Option<String>, host_online: Option<bool>,
        runner_online: Option<bool>, runner_bound: Option<bool>, host_resumable: Option<bool>,
        parent_id: Option<String>, side_chat_source_id: Option<String>,
        routing_mode: Option<String>,
        #[uniffi(default)] side_chat_allowed: Option<bool>,
        #[uniffi(default)] sandbox_profile: Option<SandboxProfileName>,
        #[uniffi(default)] is_side_chat: bool,
        #[uniffi(default)] closed: bool,
    }
    /// Session metadata shown with the conversation.
    [Clone, PartialEq, Eq]
    pub struct SessionHeader {
        #[uniffi(default)] goal_observation: Option<SessionGoalObservation>,
        id: String, title: String, status: TurnStatus, read_only: bool, archived: bool,
        #[uniffi(default)] workspace_files_allowed: Option<bool>,
        permission_level: Option<i64>, failure_message: Option<String>,
        settings: Option<SessionSettings>,
        #[uniffi(default)] is_placeholder: bool,
        #[uniffi(default)] sandbox_launch: Option<SandboxLaunch>,
    }
    /// Delta of one conversation's transcript.
    [Clone, PartialEq, Eq]
    pub struct TranscriptChange {
        rows: Vec<RowOp>, header: Option<SessionHeader>, sections: Option<Vec<EventSection>>,
    }
    /// One status entry in a task's history.
    pub struct TaskHistoryEntry {
        id: String, status: StepStatus, label: String, text: Option<String>,
        created_at: i64, restarted: bool,
    }
    /// One row of the Tasks tab.
    pub struct TaskRow {
        id: String, number: u32, name: String, state: StepState, state_label: String,
        native: bool, detail: Option<TaskDetail>, goal: Option<String>, ended_at: Option<i64>,
        started_at: Option<i64>, counts_up: bool, action: Option<TaskAction>,
        action_title: Option<String>, marker_id: Option<String>, failed_names: Vec<String>,
        depends_on_names: Vec<String>, pending_names: Vec<String>, history: Vec<TaskHistoryEntry>,
    }
    /// Task count badge by state.
    pub struct TaskCount { state: StepState, text: String }
    /// Tasks tab view state for a session.
    pub struct TasksView {
        plan_name: Option<String>, workflow_id: Option<String>, from_plan: bool, native: bool,
        updated_at: Option<i64>, summary: String,
        #[uniffi(default)] finished: u32,
        #[uniffi(default)] preview: Option<String>,
        counts: Vec<TaskCount>, paused: Option<String>, can_stop: bool,
        #[uniffi(default)] stopping: bool,
        can_continue: bool, rows: Vec<TaskRow>,
    }
    /// Initial draft and delivery mode for a side chat.
    [Clone, PartialEq, Eq]
    pub struct SideChatStart { draft: String, delivery: SideChatDelivery }
    /// A side chat created by its first message.
    [Clone, PartialEq, Eq]
    pub struct CreatedSideChat { session_id: String, first_message: FirstMessage }
    /// Timestamped goal update reported by the session's harness.
    pub struct SessionGoalObservation {
        source: String, reported_at: i64, goal: Option<SessionGoal>,
    }
    /// Active or paused session goal reported by the harness.
    pub struct SessionGoal {
        objective: String, status: String, token_budget: Option<u64>,
        tokens_used: u64, time_used_seconds: u64, can_pause: bool, can_resume: bool,
    }
}

/// One edit to the transcript row list.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
#[allow(missing_docs, reason = "variants mirror reducer row operations")]
pub enum RowOp {
    Insert { index: u32, row: Row },
    Update { index: u32, row: Row },
    Remove { id: String },
}

/// How a side chat's first message reaches an agent.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
#[allow(missing_docs, reason = "variants mirror side-chat delivery strategies")]
pub enum SideChatDelivery {
    ForkThenSend,
    SendToParent,
}

/// Outcome of a side chat's first message.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
#[allow(missing_docs, reason = "variants mirror side-chat startup outcomes")]
pub enum StartedSideChat {
    Created { side_chat: CreatedSideChat },
    AwaitingFork,
}

struct_from!(core::Activity => Activity {
    same: [kind, title, summary, status, details],
    pre(activity): { is_failure: activity.is_failure(), recovery: activity.recovery() },
});

struct_from!(core::Row => Row {
    same: [
        id, role, text, is_streaming, attachments, call_id, response_id, interrupted,
        author, agent, created_at, origin_session_id, startup_delivery, question_replies,
    ],
    opt_into: [activity],
    pre(row): { is_ephemeral: row.is_ephemeral(), is_activity_only: row.is_activity_only() },
});

impl From<core::RowOp> for RowOp {
    fn from(op: core::RowOp) -> Self {
        match op {
            core::RowOp::Insert { index, row } => Self::Insert {
                index,
                row: row.into(),
            },
            core::RowOp::Update { index, row } => Self::Update {
                index,
                row: row.into(),
            },
            core::RowOp::Remove { id } => Self::Remove { id },
        }
    }
}

struct_from!(omnigent_protocol::sessions::NativeModelOption => ModelOption {
    same: [id, model, display_name, default_reasoning_effort],
    set(option): {
        supported_reasoning_efforts: option
            .supported_reasoning_efforts
            .into_iter()
            .map(|effort| effort.reasoning_effort)
            .collect(),
        is_default: option.is_default.unwrap_or(false),
        hidden: option.hidden.unwrap_or(false),
    },
});

struct_from!(core::SessionSettings => SessionSettings {
    same: [
        agent_id, harness, wrapper, model_override, base_model, reasoning_effort,
        reported_reasoning_effort, host_id, host_online, runner_online, runner_bound,
        host_resumable, parent_id, side_chat_source_id, routing_mode, side_chat_allowed,
        sandbox_profile, is_side_chat, closed,
    ],
    vec_into: [model_options],
});

struct_from!(core::SessionHeader => SessionHeader {
    same: [
        id, title, status, read_only, archived, permission_level, failure_message, sandbox_launch,
    ],
    opt_into: [goal_observation, settings],
    set(header): {
        workspace_files_allowed: header
            .workspace_file_access
            .map(|access| access.editor || access.shared),
        is_placeholder: header.metadata_revision.is_none(),
    },
});

impl TranscriptChange {
    pub(crate) fn from_changes(changes: &core::ChangeSet) -> Option<Self> {
        if changes.rows.is_empty() && changes.header.is_none() && changes.sections.is_none() {
            return None;
        }
        Some(Self {
            rows: changes.rows.iter().cloned().map(Into::into).collect(),
            header: changes.header.clone().map(Into::into),
            sections: changes.sections.clone(),
        })
    }
}

impl From<tools::SideChatDelivery> for SideChatDelivery {
    fn from(delivery: tools::SideChatDelivery) -> Self {
        match delivery {
            tools::SideChatDelivery::ForkThenSend => Self::ForkThenSend,
            tools::SideChatDelivery::SendToParent { .. } => Self::SendToParent,
        }
    }
}

struct_from!(tools::SideChatStart => SideChatStart { same: [draft], into: [delivery] });
struct_from!(tools::CreatedSideChat => CreatedSideChat { same: [session_id], into: [first_message] });

impl From<tools::StartedSideChat> for StartedSideChat {
    fn from(started: tools::StartedSideChat) -> Self {
        match started {
            tools::StartedSideChat::Created(created) => Self::Created {
                side_chat: created.into(),
            },
            tools::StartedSideChat::AwaitingFork => Self::AwaitingFork,
        }
    }
}

struct_from!(tools::SessionGoalObservation => SessionGoalObservation {
    same: [source, reported_at], opt_into: [goal],
});

impl From<&SessionGoalObservation> for tools::SessionGoalObservation {
    fn from(value: &SessionGoalObservation) -> Self {
        Self {
            source: value.source.clone(),
            reported_at: value.reported_at,
            goal: value.goal.as_ref().map(|g| tools::SessionGoal {
                objective: g.objective.clone(),
                status: g.status.clone(),
                token_budget: g.token_budget,
                tokens_used: g.tokens_used,
                time_used_seconds: g.time_used_seconds,
            }),
        }
    }
}

struct_from!(tools::SessionGoal => SessionGoal {
    same: [objective, status, token_budget, tokens_used, time_used_seconds],
    pre(goal): { can_pause: goal.can_pause(), can_resume: goal.can_resume() },
});

fn task_row(row: view::TaskRow) -> TaskRow {
    let state_label = row.state.label().to_owned();
    let action_title = row.action.map(|action| action.title().to_owned());
    map_struct!(row => TaskRow {
        same: [
            id, number, name, state, native, detail, goal, ended_at, started_at, counts_up,
            action, marker_id, failed_names, depends_on_names, pending_names,
        ],
        set: {
            state_label: state_label,
            action_title: action_title,
            history: row
                .history
                .into_iter()
                .map(|entry| {
                    let label = entry.status.label().to_owned();
                    map_struct!(entry => TaskHistoryEntry {
                        same: [id, status, text, created_at, restarted],
                        set: { label: label },
                    })
                })
                .collect(),
        },
    })
}

export_fns! {
    /// Applies `ops` to `rows` in order with reference reducer semantics.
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
                    let len = rows.len();
                    let at = usize::try_from(index).unwrap_or(usize::MAX);
                    let slot = rows.get_mut(at).ok_or_else(|| {
                        core_error(core::RowOpError::OutOfBounds { index, len })
                    })?;
                    if slot.id != row.id {
                        return Err(core_error(core::RowOpError::IdMismatch {
                            index,
                            expected: row.id,
                            found: slot.id.clone(),
                        }));
                    }
                    *slot = row;
                }
                RowOp::Remove { id } => {
                    let at = rows.iter().position(|row| row.id == id).ok_or_else(|| {
                        core_error(core::RowOpError::MissingRow { id: id.clone() })
                    })?;
                    rows.remove(at);
                }
            }
        }
        Ok(rows)
    };
    /// Computes the Tasks tab state from journal entries and native tasks.
    fn tasks_view(
        entries: Vec<JournalEntry>,
        native_tasks: Vec<NativeTask>,
        native_markers: Vec<String>,
        context: TasksContext,
    ) -> TasksView => {
        let markers: BTreeSet<String> = native_markers.into_iter().collect();
        let shown = view::tasks_view(&entries, &native_tasks, &markers, context);
        map_struct!(shown => TasksView {
            same: [
                plan_name, workflow_id, from_plan, native, updated_at, summary, preview, paused,
                can_stop, stopping, can_continue,
            ],
            set: {
                finished: u32::try_from(shown.finished).unwrap_or(u32::MAX),
                counts: shown.counts.into_iter().map(|(state, text)| TaskCount { state, text }).collect(),
                rows: shown.rows.into_iter().map(task_row).collect(),
            },
        })
    };
    /// Merges journal entry slices in position order without duplicates.
    fn merge_journal_entries(entries: Vec<JournalEntry>, added: Vec<JournalEntry>) -> Vec<JournalEntry>
        => journal::merge_journal_entries(&[&entries, &added]);
    /// Returns the message sent by the plan play control.
    fn continue_plan_message(plan_name: Option<String>) -> String
        => journal_messages::continue_plan_message(plan_name.as_deref());
    /// Returns the message sent by the plan stop control.
    fn stop_plan_message(plan_name: Option<String>) -> String
        => journal_messages::stop_plan_message(plan_name.as_deref());
    /// Returns the initial draft and delivery mode for a side chat.
    fn side_chat_start(harness: Option<String>, quote: Option<String>) -> SideChatStart
        => tools::side_chat_start(harness.as_deref(), quote.as_deref()).into();
    /// Returns whether `text` asks the agent to fork a side chat.
    fn message_forks_side_chat(harness: Option<String>, text: String) -> bool
        => tools::message_forks_side_chat(harness.as_deref(), &text);
    /// Returns whether a session offers side chats to its viewer.
    fn offers_side_chat(
        harness: Option<String>,
        side_chat_allowed: Option<bool>,
        permission_level: Option<i64>,
    ) -> bool => tools::offers_side_chat(harness.as_deref(), side_chat_allowed, permission_level);
    /// Returns whether Codex plan mode applies and is active.
    fn codex_plan_mode(wrapper: Option<String>, collaboration_mode: Option<String>) -> Option<bool>
        => tools::codex_plan_mode(wrapper.as_deref(), collaboration_mode.as_deref());
    /// Returns how a session takes a goal, if supported.
    fn goal_control(
        wrapper: Option<String>,
        harness: Option<String>,
        agent_name: Option<String>,
        parent_id: Option<String>,
    ) -> Option<GoalControl> => tools::goal_control(
        wrapper.as_deref(),
        harness.as_deref(),
        agent_name.as_deref(),
        parent_id.as_deref(),
    );
}

session_methods! {
    /// Exports `session_id`'s metadata and history as JSON Lines.
    fwd export_transcript(session_id: String = r) -> String;
    /// Reads agent info for `agent_id` in `session_id`.
    fwd agent_info(session_id: String = r, agent_id: String = r) -> AgentInfo;
    /// Recovers `session_id`'s failed turn.
    fwd recover_turn(session_id: String = r, recovery: FailureRecovery) -> bool;
    /// Reads a page of raw JSON items for `session_id`.
    fwd raw_session_items(session_id: String = r, after: Option<String> = d) -> RawSessionItemsPage;
    /// Returns kept stream log events for `session_id`.
    fn session_stream_log(session_id: String, after: Option<u64>) -> Vec<StreamLogEvent>
        => |s| s.stream_log(&session_id, after);
    /// Reads `session_id`'s journal in position order.
    fwd session_journal(session_id: String = r) -> Vec<JournalEntry>;
    /// Reads journal entries after `after_id` for `session_id`.
    fwd session_journal_since(session_id: String = r, after_id: String = r) -> Option<Vec<JournalEntry>>;
    /// Lists visible side chats for `session_id`.
    fwd list_side_chats(session_id: String = r) -> Vec<String>;
    /// Sends a new side chat's first message.
    async fn start_side_chat(
        session_id: String,
        harness: Option<String>,
        text: String,
        model_override: Option<String>,
        reasoning_effort: Option<String>,
    ) -> StartedSideChat => into |s| async move {
        let config = tools::SideChatConfig { model_override, reasoning_effort };
        s.start_side_chat(&session_id, harness.as_deref(), &text, &config).await
    };
    /// Turns Codex plan mode on or off.
    fwd set_plan_mode(session_id: String = r, on: bool) -> bool;
    /// Reads the session's goal.
    fwd session_goal(session_id: String = r) -> Option<SessionGoal> => opt;
    /// Refreshes the native goal for `session_id`.
    fwd refresh_session_goal(session_id: String = r, strict: bool) -> Option<SessionGoal> => opt;
    /// Sets the session's goal.
    fwd set_session_goal(
        session_id: String = r,
        objective: String = r,
        token_budget: Option<u64>,
        active: Option<bool>,
    ) -> Option<SessionGoal> => opt;
    /// Pauses or resumes the session's goal.
    fwd set_session_goal_active(session_id: String = r, active: bool) -> Option<SessionGoal> => opt;
    /// Clears the session's goal.
    fwd clear_session_goal(session_id: String = r) -> bool;
    /// Reads the `/mcp` panel for `session_id`.
    async fn session_mcp_panel(
        session_id: String,
        agent_id: Option<String>,
        harness: Option<String>,
        host_id: Option<String>,
    ) -> McpPanel => |s| async move {
        s.session_mcp_panel(mcp_core::McpPanelSession {
            session_id: &session_id,
            agent_id: agent_id.as_deref(),
            harness: harness.as_deref(),
            host_id: host_id.as_deref(),
        }).await
    };
    /// Dismisses a quick answer in `session_id`'s terminal.
    fwd dismiss_quick_answer(session_id: String = r) -> ();
    /// Reconnects a live MCP server for `session_id`.
    fwd reconnect_live_mcp_server(session_id: String = r, name: String = r) -> Option<String>;
}
