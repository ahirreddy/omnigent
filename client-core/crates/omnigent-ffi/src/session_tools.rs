//! The composer's session tools: side chats, Codex plan mode and the session goal.
//!
//! The rules are `omnigent_core::session_tools`'s.

use omnigent_core::session_mcp as mcp_core;
pub use omnigent_core::session_mcp::{
    McpAccount, McpLive as McpLiveState, McpPanel, McpPanelRow, McpSignIn,
};
use omnigent_core::session_tools as core;
pub use omnigent_core::session_tools::GoalControl;

use crate::client::ClientCore;
use crate::creation::FirstMessage;
use crate::macros::{map_struct, session_methods};

/// How a side chat's first message reaches an agent.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum SideChatDelivery {
    /// The server forks the conversation and the message goes to the fork.
    ForkThenSend,
    /// The message goes to the session itself, whose agent forks and reports the side chat as a
    /// new child: wait for that child after `start_side_chat`.
    SendToParent,
}

impl From<core::SideChatDelivery> for SideChatDelivery {
    fn from(delivery: core::SideChatDelivery) -> Self {
        match delivery {
            core::SideChatDelivery::ForkThenSend => Self::ForkThenSend,
            core::SideChatDelivery::SendToParent { .. } => Self::SendToParent,
        }
    }
}

/// How a side chat starts: as a draft in a tab of its own, whatever the harness.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct SideChatStart {
    /// The composer's starting text, empty or a quote.
    pub draft: String,
    /// How the first message sent from it is delivered (`start_side_chat`).
    pub delivery: SideChatDelivery,
}

impl From<core::SideChatStart> for SideChatStart {
    fn from(start: core::SideChatStart) -> Self {
        Self {
            draft: start.draft,
            delivery: start.delivery.into(),
        }
    }
}

/// A side chat created by its first message.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct CreatedSideChat {
    /// The side chat session.
    pub session_id: String,
    /// The first message's outcome. The session exists either way: retry the send to it.
    pub first_message: FirstMessage,
}

impl From<core::CreatedSideChat> for CreatedSideChat {
    fn from(created: core::CreatedSideChat) -> Self {
        Self {
            session_id: created.session_id,
            first_message: created.first_message.into(),
        }
    }
}

/// What a side chat's first message did.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum StartedSideChat {
    /// The server forked the side chat.
    Created {
        /// The side chat and how its first message went.
        side_chat: CreatedSideChat,
    },
    /// The session's agent took the question and forks the side chat itself: it is the next
    /// child the session reports.
    AwaitingFork,
}

impl From<core::StartedSideChat> for StartedSideChat {
    fn from(started: core::StartedSideChat) -> Self {
        match started {
            core::StartedSideChat::Created(created) => Self::Created {
                side_chat: created.into(),
            },
            core::StartedSideChat::AwaitingFork => Self::AwaitingFork,
        }
    }
}

/// How a side chat of a session on `harness` starts, with a `quote` (selected transcript text)
/// quoted in its composer. Makes no request.
#[uniffi::export]
pub fn side_chat_start(harness: Option<String>, quote: Option<String>) -> SideChatStart {
    core::side_chat_start(harness.as_deref(), quote.as_deref()).into()
}

/// Whether `text`, sent as a message to a session on `harness`, asks its agent to fork a side
/// chat. The server never echoes such a message into the session's transcript.
#[uniffi::export]
pub fn message_forks_side_chat(harness: Option<String>, text: String) -> bool {
    core::message_forks_side_chat(harness.as_deref(), &text)
}

/// Whether a session offers side chats to its viewer: its harness is known and the server
/// allows it, or, where the server does not say, the viewer's `permission_level` does.
#[uniffi::export]
pub fn offers_side_chat(
    harness: Option<String>,
    side_chat_allowed: Option<bool>,
    permission_level: Option<i64>,
) -> bool {
    core::offers_side_chat(harness.as_deref(), side_chat_allowed, permission_level)
}

/// A timestamped goal update from the session's own harness.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct SessionGoalObservation {
    /// Harness that owns this goal.
    pub source: String,
    /// Observation time in epoch microseconds.
    pub reported_at: i64,
    /// None when the harness explicitly cleared its goal.
    pub goal: Option<SessionGoal>,
}

impl From<core::SessionGoalObservation> for SessionGoalObservation {
    fn from(value: core::SessionGoalObservation) -> Self {
        Self {
            source: value.source,
            reported_at: value.reported_at,
            goal: value.goal.map(Into::into),
        }
    }
}

impl From<&SessionGoalObservation> for core::SessionGoalObservation {
    fn from(value: &SessionGoalObservation) -> Self {
        Self {
            source: value.source.clone(),
            reported_at: value.reported_at,
            goal: value.goal.as_ref().map(|g| core::SessionGoal {
                objective: g.objective.clone(),
                status: g.status.clone(),
                token_budget: g.token_budget,
                tokens_used: g.tokens_used,
                time_used_seconds: g.time_used_seconds,
            }),
        }
    }
}

/// A session goal as the harness reports it.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct SessionGoal {
    /// What the agent works toward.
    pub objective: String,
    /// The harness's status, for example `active`, `paused` or `budgetLimited`.
    pub status: String,
    /// The token cap, when set.
    pub token_budget: Option<u64>,
    /// Tokens spent on the goal.
    pub tokens_used: u64,
    /// Seconds spent on the goal.
    pub time_used_seconds: u64,
    /// The user can pause it.
    pub can_pause: bool,
    /// The user can resume it.
    pub can_resume: bool,
}

impl From<core::SessionGoal> for SessionGoal {
    fn from(goal: core::SessionGoal) -> Self {
        let (can_pause, can_resume) = (goal.can_pause(), goal.can_resume());
        map_struct!(goal => Self {
            same: [objective, status, token_budget, tokens_used, time_used_seconds],
            set: { can_pause: can_pause, can_resume: can_resume },
        })
    }
}

/// Whether Codex plan mode applies to a session (`None` when it does not) and whether it is on.
/// `collaboration_mode` is the mode as reported, in any case.
#[uniffi::export]
pub fn codex_plan_mode(
    wrapper: Option<String>,
    collaboration_mode: Option<String>,
) -> Option<bool> {
    core::codex_plan_mode(wrapper.as_deref(), collaboration_mode.as_deref())
}

/// How a session takes a goal, or `None` when it has no goal control.
#[uniffi::export]
pub fn goal_control(
    wrapper: Option<String>,
    harness: Option<String>,
    agent_name: Option<String>,
    parent_id: Option<String>,
) -> Option<GoalControl> {
    core::goal_control(
        wrapper.as_deref(),
        harness.as_deref(),
        agent_name.as_deref(),
        parent_id.as_deref(),
    )
}

session_methods! {
    /// Side chats visible to this viewer in the parent session's workspace.
    async fn list_side_chats(session_id: String) -> Vec<String>
        => |s| s.list_side_chats(&session_id);
    /// Sends a new side chat's first message, `text`, the way the harness of `session_id` takes it.
    async fn start_side_chat(
        session_id: String,
        harness: Option<String>,
        text: String,
        model_override: Option<String>,
        reasoning_effort: Option<String>,
    ) -> StartedSideChat
        => into |s| async move {
            let config = core::SideChatConfig { model_override, reasoning_effort };
            s.start_side_chat(&session_id, harness.as_deref(), &text, &config).await
        };
    /// Turns Codex plan mode on or off. Returns whether it is on afterwards.
    async fn set_plan_mode(session_id: String, on: bool) -> bool
        => |s| s.set_plan_mode(&session_id, on);
    /// The session's goal, or `None` when it has none.
    async fn session_goal(session_id: String) -> Option<SessionGoal>
        => opt |s| s.session_goal(&session_id);
    /// Reads the native goal interactively or in the background, preserving ambiguous results.
    async fn refresh_session_goal(session_id: String, strict: bool) -> Option<SessionGoal>
        => opt |s| s.refresh_session_goal(&session_id, strict);
    /// Sets the goal: `objective`, the token cap (`None` clears it) and whether it runs or pauses.
    async fn set_session_goal(
        session_id: String,
        objective: String,
        token_budget: Option<u64>,
        active: Option<bool>,
    ) -> Option<SessionGoal>
        => opt |s| s.set_session_goal(&session_id, &objective, token_budget, active);
    /// Pauses (`false`) or resumes (`true`) the goal.
    async fn set_session_goal_active(session_id: String, active: bool) -> Option<SessionGoal>
        => opt |s| s.set_session_goal_active(&session_id, active);
    /// Clears the goal. Returns whether there was one.
    async fn clear_session_goal(session_id: String) -> bool
        => |s| s.clear_session_goal(&session_id);
    /// The `/mcp` panel for `session_id`, whose agent, harness and routing host are as given.
    async fn session_mcp_panel(
        session_id: String,
        agent_id: Option<String>,
        harness: Option<String>,
        host_id: Option<String>,
    ) -> McpPanel
        => |s| async move {
            s.session_mcp_panel(mcp_core::McpPanelSession {
                session_id: &session_id,
                agent_id: agent_id.as_deref(),
                harness: harness.as_deref(),
                host_id: host_id.as_deref(),
            })
            .await
        };
    /// Tells `session_id`'s terminal that its `/btw` answer was closed here.
    async fn dismiss_quick_answer(session_id: String) -> ()
        => |s| s.dismiss_quick_answer(&session_id);
    /// Reconnects `session_id`'s live MCP server `name`; the harness's reason when it refused.
    async fn reconnect_live_mcp_server(session_id: String, name: String) -> Option<String>
        => |s| s.reconnect_live_mcp_server(&session_id, &name);
}
