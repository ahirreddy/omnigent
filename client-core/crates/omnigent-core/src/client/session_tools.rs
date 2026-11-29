//! The composer's session tools, as the web's Add (+) menu has them: side chats, Codex plan
//! mode and the session goal.
//!
//! - A side chat opens as a draft in a tab of its own and exists only once its first message is
//!   sent ([`ClientCore::start_side_chat`], web `startPendingSideChat`). For most harnesses the
//!   server forks the conversation (`POST …/fork` with `side_chat: true`), bound to the parent's
//!   live runner, relaunching the parent first when its runner stopped. Codex forks its own
//!   thread instead: the message goes to the parent as `/side <question>`, which its runner
//!   takes as the request to fork, and the fork is the next child the parent reports.
//! - Plan mode is Codex-native's collaboration mode (`PATCH` `collaboration_mode`).
//! - The goal is Codex-native's `…/codex_goal`; Claude Code native sessions and top-level Polly
//!   sessions on the Claude SDK or Codex take a `/goal <condition>` command instead (web
//!   `shouldShow*GoalControl`).

use std::collections::BTreeMap;

use serde_json::{Map, Value, json};

use super::create::FirstMessage;
use super::events::SendPayload;
use super::json::{as_object, opt_str};
use super::requests::validate_identifier;
use super::sessions::decode_snapshot_value;
use super::{ClientCore, SessionError, lock};
use crate::http::HttpTransport;
use crate::terminal::OWNER_LEVEL;

/// What goes before a side question sent to a session whose agent forks the side chat itself.
pub const SIDE_CHAT_COMMAND_PREFIX: &str = "/side ";
/// What the composer sends to start a goal on harnesses that take it as a command.
pub const GOAL_COMMAND_PREFIX: &str = "/goal ";
/// The title of a side chat session.
pub const SIDE_CHAT_TITLE: &str = "Side chat";
const SIDE_CHAT_DISCONNECTED: &str =
    "This session is disconnected. Reconnect it before starting a side chat.";
const CODEX_NATIVE_HARNESS: &str = "codex-native";
/// Marks a session forked as a side chat (`"1"`); the server hides it from the session list.
pub const SIDE_CHAT_LABEL: &str = "omnigent.side_chat";
/// The session a side chat was forked from.
pub const SIDE_CHAT_SOURCE_LABEL: &str = "omnigent.side_chat.source_id";
const FORK_SOURCE_LABEL: &str = "omnigent.fork.source_id";
/// The name the Codex runner gives a child: [`SIDE_CHAT_TITLE`] for its `/side` fork.
const CODEX_NICKNAME_LABEL: &str = "omnigent.codex_native.agent_nickname";
/// `"true"` on a session that takes no more messages: a closed sub-agent, or a Codex side chat
/// whose fork went away with its runner.
const CLOSED_LABEL: &str = "omnigent.closed";
/// `"true"` when the server can restore a closed Codex side chat from its saved context.
const SIDE_CHAT_RESUME_LABEL: &str = "omnigent.codex_native.side_chat_resume";
const WRAPPER_LABEL: &str = "omnigent.wrapper";
const CODEX_NATIVE_WRAPPER: &str = "codex-native-ui";
const CLAUDE_NATIVE_WRAPPER: &str = "claude-code-native-ui";
const CODEX_SUBAGENT_WRAPPER: &str = "codex-native-ui-subagent";
const COLLABORATION_LABEL: &str = "omnigent.codex_native.collaboration_mode";
const PLAN: &str = "plan";

/// How a side chat's first message reaches an agent.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum SideChatDelivery {
    /// The server forks the conversation and the message goes to the fork
    /// ([`ClientCore::create_side_chat`]).
    ForkThenSend,
    /// `prefix` and the message go to the session itself: its agent forks its own thread and
    /// reports the side chat as a new child.
    SendToParent {
        /// What goes before the message, [`SIDE_CHAT_COMMAND_PREFIX`].
        prefix: String,
    },
}

/// How a side chat starts: as a draft in a tab of its own, whatever the harness.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SideChatStart {
    /// The composer's starting text, empty or a quote.
    pub draft: String,
    /// How the first message sent from it is delivered.
    pub delivery: SideChatDelivery,
}

/// The model and effort a new side chat starts on (web `SideChatModelSettings`); `None` keeps
/// what the session it forks runs.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct SideChatConfig {
    /// The model.
    pub model_override: Option<String>,
    /// The reasoning effort.
    pub reasoning_effort: Option<String>,
}

/// A side chat created by its first message.
#[derive(Debug, Clone, PartialEq)]
pub struct CreatedSideChat {
    /// The side chat session.
    pub session_id: String,
    /// The first message's outcome. The session exists either way: retry the send to it.
    pub first_message: FirstMessage,
}

/// What a side chat's first message did ([`ClientCore::start_side_chat`]).
#[derive(Debug, Clone, PartialEq)]
pub enum StartedSideChat {
    /// The server forked the side chat.
    Created(CreatedSideChat),
    /// The session's agent took the question and forks the side chat itself: it is the next
    /// child the session reports.
    AwaitingFork,
}

fn side_chat_delivery(harness: Option<&str>) -> SideChatDelivery {
    if harness == Some(CODEX_NATIVE_HARNESS) {
        SideChatDelivery::SendToParent {
            prefix: SIDE_CHAT_COMMAND_PREFIX.to_owned(),
        }
    } else {
        SideChatDelivery::ForkThenSend
    }
}

/// How a side chat of a session on `harness` starts, with a `quote` (text selected in the
/// transcript) quoted in its composer. Makes no request.
#[must_use]
pub fn side_chat_start(harness: Option<&str>, quote: Option<&str>) -> SideChatStart {
    SideChatStart {
        draft: quote
            .map(|quote| reply_quote("", quote))
            .unwrap_or_default(),
        delivery: side_chat_delivery(harness),
    }
}

/// Whether `text`, sent as a message to a session on `harness`, asks its agent to fork a side
/// chat (the server's `side_chat_question_from_text`).
///
/// The server never echoes such a message into the session's transcript.
#[must_use]
pub fn message_forks_side_chat(harness: Option<&str>, text: &str) -> bool {
    let SideChatDelivery::SendToParent { prefix } = side_chat_delivery(harness) else {
        return false;
    };
    text.trim_start()
        .strip_prefix(prefix.as_str())
        .is_some_and(|question| !question.trim().is_empty())
}

/// Whether a session offers side chats to its viewer (web `supportsSideChat` with
/// `useCanStartSideChat`): its harness is known and the server allows it.
///
/// Only the owner of the session's root may; a server that does not say leaves it to the
/// viewer's `permission_level`.
#[must_use]
pub fn offers_side_chat(
    harness: Option<&str>,
    side_chat_allowed: Option<bool>,
    permission_level: Option<i64>,
) -> bool {
    harness.is_some_and(|harness| !harness.is_empty())
        && side_chat_allowed
            .unwrap_or_else(|| permission_level.is_none_or(|level| level >= OWNER_LEVEL))
}

/// The session a side chat was forked from, from its labels; `None` for any other session.
#[must_use]
pub fn side_chat_source_id(labels: &BTreeMap<String, String>) -> Option<&str> {
    labels
        .get(SIDE_CHAT_SOURCE_LABEL)
        .or_else(|| {
            (labels.get(SIDE_CHAT_LABEL).map(String::as_str) == Some("1"))
                .then(|| labels.get(FORK_SOURCE_LABEL))
                .flatten()
        })
        .map(String::as_str)
        .filter(|id| !id.is_empty())
}

/// Whether a session's labels, read through `label`, make it a side chat: a server fork, or
/// the Codex runner's `/side` fork, which is listed as a sub-agent (server
/// `is_side_chat_child`).
#[must_use]
pub fn is_side_chat<'a>(label: impl Fn(&str) -> Option<&'a str>) -> bool {
    label(CODEX_NICKNAME_LABEL) == Some(SIDE_CHAT_TITLE)
        || label(SIDE_CHAT_SOURCE_LABEL).is_some_and(|id| !id.is_empty())
        || label(SIDE_CHAT_LABEL) == Some("1")
}

/// Whether a session's labels, read through `label`, say it takes no more messages.
///
/// As web `readOnlyReasonForSessionLabels`: a closed Codex `/side` chat the server can resume
/// still takes them, since the next message resumes it.
#[must_use]
pub fn is_closed<'a>(label: impl Fn(&str) -> Option<&'a str>) -> bool {
    let resumable = label(WRAPPER_LABEL) == Some(CODEX_SUBAGENT_WRAPPER)
        && label(CODEX_NICKNAME_LABEL) == Some(SIDE_CHAT_TITLE)
        && label(SIDE_CHAT_RESUME_LABEL) == Some("true");
    label(CLOSED_LABEL) == Some("true") && !resumable
}

/// When a server-forked side chat began: the history it copied from its parent was created
/// before it. `None` for other sessions, and for Codex's native fork, which copies nothing.
#[must_use]
pub fn side_chat_inherited_before(
    labels: Option<&BTreeMap<String, String>>,
    harness: Option<&str>,
    created_at: i64,
) -> Option<i64> {
    let forked =
        labels.is_some_and(|labels| labels.get(SIDE_CHAT_LABEL).map(String::as_str) == Some("1"));
    (forked && harness != Some(CODEX_NATIVE_HARNESS)).then_some(created_at)
}

/// How a session takes a goal.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum GoalControl {
    /// Through the goal endpoints, with progress and pause.
    Managed,
    /// As a `/goal <condition>` message to `backend` ("Claude", "Codex").
    Command {
        /// The agent that runs the goal.
        backend: String,
    },
}

pub use omnigent_protocol::goal::{SessionGoal, SessionGoalObservation};

/// Whether Codex plan mode applies to a session (`None` when it does not) and whether it is on.
/// `collaboration_mode` is the mode as reported, in any case.
#[must_use]
pub fn codex_plan_mode(wrapper: Option<&str>, collaboration_mode: Option<&str>) -> Option<bool> {
    (wrapper == Some(CODEX_NATIVE_WRAPPER))
        .then(|| collaboration_mode.is_some_and(|mode| mode.eq_ignore_ascii_case(PLAN)))
}

/// How a session takes a goal, or `None` when it has no goal control.
#[must_use]
pub fn goal_control(
    wrapper: Option<&str>,
    harness: Option<&str>,
    agent_name: Option<&str>,
    parent_id: Option<&str>,
) -> Option<GoalControl> {
    if wrapper == Some(CODEX_NATIVE_WRAPPER)
        || (wrapper.is_none() && harness == Some(CODEX_NATIVE_HARNESS))
    {
        return Some(GoalControl::Managed);
    }
    // Claude Code's own `/goal`, which the bridge hands to the TUI as a command.
    if wrapper == Some(CLAUDE_NATIVE_WRAPPER)
        || (wrapper.is_none() && harness == Some("claude-native"))
    {
        return Some(GoalControl::Command {
            backend: "Claude".to_owned(),
        });
    }
    let polly = parent_id.is_none_or(str::is_empty)
        && agent_name.is_some_and(|name| name.eq_ignore_ascii_case("polly"));
    let backend = match harness {
        Some("claude-sdk") => "Claude",
        Some("codex") => "Codex",
        _ => return None,
    };
    polly.then(|| GoalControl::Command {
        backend: backend.to_owned(),
    })
}

/// The message that starts a goal on a [`GoalControl::Command`] session; `None` when blank.
#[must_use]
pub fn goal_command(condition: &str) -> Option<String> {
    let condition = condition.trim();
    (!condition.is_empty()).then(|| format!("{GOAL_COMMAND_PREFIX}{condition}"))
}

/// `draft` with `selection` quoted after it as a Markdown block quote, then an empty paragraph
/// to type the reply in (web `appendReplyQuote`, serialized). A blank selection changes nothing.
#[must_use]
pub fn reply_quote(draft: &str, selection: &str) -> String {
    let selection = selection.replace("\r\n", "\n").replace('\r', "\n");
    let selection = selection.trim_matches('\n');
    if selection.trim().is_empty() {
        return draft.to_owned();
    }
    let quote: Vec<String> = selection.lines().map(|line| format!("> {line}")).collect();
    let quote = quote.join("\n");
    // A blank line between the draft and the quote, counting the newlines it already ends with.
    let trailing = draft.len() - draft.trim_end_matches('\n').len();
    let separator = if draft.is_empty() {
        ""
    } else {
        "\n\n".get(trailing.min(2)..).unwrap_or_default()
    };
    format!("{draft}{separator}{quote}\n\n")
}

fn goal_path(session_id: &str) -> String {
    format!("/v1/sessions/{session_id}/codex_goal")
}

/// The `goal` of a goal response; `None` when there is none.
fn decode_goal(value: &Value) -> Result<Option<SessionGoal>, String> {
    let object = as_object(value, "goal response")?;
    let goal = object.get("goal").ok_or("`goal` is missing")?;
    if goal.is_null() {
        return Ok(None);
    }
    let goal = as_object(goal, "goal")?;
    let count = |key: &str| -> Result<Option<u64>, String> {
        match goal.get(key) {
            None | Some(Value::Null) => Ok(None),
            Some(value) => value
                .as_u64()
                .map(Some)
                .ok_or_else(|| format!("`{key}` is not a count")),
        }
    };
    Ok(Some(SessionGoal {
        objective: opt_str(goal, "objective")?.ok_or("`objective` is missing")?,
        status: opt_str(goal, "status")?.ok_or("`status` is missing")?,
        token_budget: count("token_budget")?,
        tokens_used: count("tokens_used")?.unwrap_or_default(),
        time_used_seconds: count("time_used_seconds")?.unwrap_or_default(),
    }))
}

impl<T: HttpTransport> ClientCore<T> {
    /// The first page of side chats the server lets this viewer discover for the parent.
    /// Servers predating discovery return an empty list.
    ///
    /// # Errors
    ///
    /// Returns session read errors or a malformed list.
    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    pub async fn list_side_chats(&self, parent_id: &str) -> Result<Vec<String>, SessionError> {
        validate_identifier(parent_id)?;
        let epoch = lock(&self.state).epoch;
        let path = format!("/v1/sessions/{parent_id}/side_chats");
        let value = match self.get_json(&path, &[("limit", "20".into())]).await {
            Err(SessionError::HttpStatus { status: 404 }) => return Ok(Vec::new()),
            result => result?,
        };
        let malformed = || SessionError::MalformedResponse {
            detail: format!("{path}: expected a list of side chat ids"),
        };
        let rows = value
            .get("data")
            .and_then(Value::as_array)
            .ok_or_else(malformed)?;
        let mut children = Vec::new();
        for row in rows.iter().take(20) {
            let id = row
                .get("id")
                .and_then(Value::as_str)
                .ok_or_else(malformed)?;
            validate_identifier(id)?;
            if id != parent_id && !children.iter().any(|existing| existing == id) {
                children.push(id.to_owned());
            }
        }
        let mut state = lock(&self.state);
        if state.epoch != epoch || !state.is_connected() {
            return Err(SessionError::NotConnected);
        }
        for child in &children {
            state.routing.record_parent(child, parent_id);
            state.side_chats.insert(child.clone());
        }
        Ok(children)
    }

    /// Sends a new side chat's first message, `text`, the way the harness of `source_id` takes
    /// it ([`side_chat_start`]): by forking on the server and sending to the fork, or by asking
    /// the session's own agent to fork. The second posts to `source_id` outside its composer:
    /// that draft and its submission ledger are untouched, and the transcript gets no row.
    ///
    /// # Errors
    ///
    /// As [`Self::create_side_chat`]. Asking the agent also fails with the message errors of a
    /// send: [`SessionError::StreamNotReady`] while the session's stream is not live (its fork
    /// could not be seen), [`SessionError::HostOffline`], [`SessionError::MessageDenied`], the
    /// server's refusal (a host too old to fork says so) and
    /// [`SessionError::DeliveryUncertain`].
    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    pub async fn start_side_chat(
        &self,
        source_id: &str,
        harness: Option<&str>,
        text: &str,
        config: &SideChatConfig,
    ) -> Result<StartedSideChat, SessionError> {
        match side_chat_delivery(harness) {
            SideChatDelivery::ForkThenSend => self
                .create_side_chat(source_id, text, config)
                .await
                .map(StartedSideChat::Created),
            SideChatDelivery::SendToParent { prefix } => {
                let result = self.ask_agent_to_fork(source_id, &prefix, text).await;
                self.dispatch();
                result.map(|()| StartedSideChat::AwaitingFork)
            }
        }
    }

    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    async fn ask_agent_to_fork(
        &self,
        source_id: &str,
        prefix: &str,
        text: &str,
    ) -> Result<(), SessionError> {
        if text.trim().is_empty() {
            return Err(SessionError::EmptyMessage);
        }
        validate_identifier(source_id)?;
        let command = format!("{prefix}{text}");
        self.post_message(source_id, &command, &SendPayload::Message, &[], true, None)
            .await
            .map(|_| ())
    }

    /// Creates a side chat of `source_id` on the server, on `config`'s model and effort, and
    /// sends `text` as its first message (web `createSideChat`). Once the side chat exists the result is `Ok`: a failed first
    /// message is reported in [`CreatedSideChat::first_message`], to be sent again to the side
    /// chat, never by creating another.
    ///
    /// # Errors
    ///
    /// [`SessionError::EmptyMessage`] and [`SessionError::InvalidIdentifier`] before any request;
    /// the read and write errors; [`SessionError::ExecutionUnavailable`] when the session's runner
    /// is gone and cannot be relaunched; [`SessionError::DeliveryUncertain`] when the fork may
    /// exist or the binding's acknowledgement is unreadable. A failed runner binding is returned
    /// as its write error: the side chat exists but is unbound.
    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    pub async fn create_side_chat(
        &self,
        source_id: &str,
        text: &str,
        config: &SideChatConfig,
    ) -> Result<CreatedSideChat, SessionError> {
        let result = async {
            if text.trim().is_empty() {
                return Err(SessionError::EmptyMessage);
            }
            validate_identifier(source_id)?;
            let session_id = self.fork_side_chat(source_id, config).await?;
            let first_message = match self.send(&session_id, text, false).await {
                Ok(sent) => FirstMessage::Sent(sent),
                Err(error) => FirstMessage::Failed(error),
            };
            Ok(CreatedSideChat {
                session_id,
                first_message,
            })
        }
        .await;
        self.dispatch();
        result
    }

    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    async fn fork_side_chat(
        &self,
        source_id: &str,
        config: &SideChatConfig,
    ) -> Result<String, SessionError> {
        let (mut decoded, _) = self.fetch_snapshot(source_id).await?;
        let source = &decoded.snapshot;
        let has_host = source.host_id.value().is_some_and(|id| !id.is_empty());
        let relaunchable = source.host_online.value() != Some(&false)
            || source.host_resumable.value() == Some(&true);
        if source.runner_online.value() == Some(&false) && has_host && relaunchable {
            let events = format!("/v1/sessions/{source_id}/events");
            self.write_json(
                "POST",
                &events,
                &json!({"type": "retry_session", "data": {}}),
            )
            .await?;
            decoded = self.fetch_snapshot(source_id).await?.0;
        }
        let source = &decoded.snapshot;
        let runner_id = source
            .runner_id
            .value()
            .filter(|id| !id.is_empty())
            .cloned();
        let runner_online = source.runner_online.value().copied();
        if runner_online == Some(false) || (runner_id.is_none() && runner_online != Some(true)) {
            return Err(SessionError::ExecutionUnavailable {
                reason: SIDE_CHAT_DISCONNECTED.to_owned(),
            });
        }
        let fork = format!("/v1/sessions/{source_id}/fork");
        let mut body = Map::new();
        body.insert("title".to_owned(), json!(SIDE_CHAT_TITLE));
        body.insert("side_chat".to_owned(), json!(true));
        if let Some(model) = &config.model_override {
            body.insert("model_override".to_owned(), json!(model));
        }
        if let Some(effort) = &config.reasoning_effort {
            body.insert("reasoning_effort".to_owned(), json!(effort));
        }
        let body = Value::Object(body);
        let acknowledgement = self.write_json("POST", &fork, &body).await?;
        let receipt = self.accept_fork(acknowledgement)?;
        lock(&self.state)
            .side_chats
            .insert(receipt.session_id.clone());
        if let Some(runner_id) = runner_id {
            let path = format!("/v1/sessions/{}", receipt.session_id);
            let epoch = lock(&self.state).metadata_epoch(&receipt.session_id);
            let binding = self
                .write_json("PATCH", &path, &json!({"runner_id": runner_id}))
                .await?;
            // The first message is checked against the side chat's cached row, which the fork
            // left without a runner: the binding's acknowledgement replaces it.
            let bound = decode_snapshot_value(binding).map_err(|detail| {
                SessionError::DeliveryUncertain {
                    detail: format!("unreadable {path} acknowledgement: {detail}"),
                }
            })?;
            lock(&self.state).accept_projection(&bound.projection, epoch)?;
        }
        Ok(receipt.session_id)
    }

    /// Turns Codex plan mode on or off for `session_id`. Returns whether it is on afterwards.
    ///
    /// # Errors
    ///
    /// [`SessionError::InvalidIdentifier`] before any request; the write errors;
    /// [`SessionError::DeliveryUncertain`] for an unreadable acknowledgement.
    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    pub async fn set_plan_mode(&self, session_id: &str, on: bool) -> Result<bool, SessionError> {
        let result = self.patch_plan_mode(session_id, on).await;
        self.dispatch();
        result
    }

    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    async fn patch_plan_mode(&self, session_id: &str, on: bool) -> Result<bool, SessionError> {
        validate_identifier(session_id)?;
        let path = format!("/v1/sessions/{session_id}");
        let mode = if on { PLAN } else { "default" };
        let acknowledgement = self
            .write_json("PATCH", &path, &json!({"collaboration_mode": mode}))
            .await?;
        let decoded = decode_snapshot_value(acknowledgement).map_err(|detail| {
            SessionError::DeliveryUncertain {
                detail: format!("unreadable {path} acknowledgement: {detail}"),
            }
        })?;
        lock(&self.state).request_rehydration(session_id);
        Ok(decoded
            .snapshot
            .labels
            .value()
            .and_then(|labels| labels.get(COLLABORATION_LABEL))
            .is_some_and(|mode| mode == PLAN))
    }

    /// The session's goal, or `None` when it has none.
    ///
    /// # Errors
    ///
    /// [`SessionError::InvalidIdentifier`] before any request; the read errors;
    /// [`SessionError::MalformedResponse`].
    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    pub async fn session_goal(
        &self,
        session_id: &str,
    ) -> Result<Option<SessionGoal>, SessionError> {
        self.refresh_session_goal(session_id, true).await
    }

    /// Reads goal availability without waking the session. Strict reads surface unavailability
    /// to the caller; a background read treats a legacy unmarked null as unconfirmed.
    ///
    /// # Errors
    ///
    /// Returns the read error or an unavailable result when the harness cannot confirm its state.
    #[allow(clippy::future_not_send, reason = "WASM transports are !Send")]
    pub async fn refresh_session_goal(
        &self,
        session_id: &str,
        strict: bool,
    ) -> Result<Option<SessionGoal>, SessionError> {
        let result = self.read_goal(session_id, strict).await;
        self.dispatch();
        result
    }

    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    async fn read_goal(
        &self,
        session_id: &str,
        strict: bool,
    ) -> Result<Option<SessionGoal>, SessionError> {
        validate_identifier(session_id)?;
        let path = goal_path(session_id);
        let mut request = self.prepare("GET", &path, &[], None)?;
        if strict {
            request.request.headers.push(crate::http::HttpHeader::new(
                "X-Omnigent-Codex-Goal-Read",
                "strict",
            ));
        }
        let value = self.read_json(request, &path).await?;
        let invalid = |detail: &str| SessionError::MalformedResponse {
            detail: format!("{path}: {detail}"),
        };
        let goal = decode_goal(&value).map_err(|detail| invalid(&detail))?;
        let available = value
            .get("available")
            .map(|v| {
                v.as_bool()
                    .ok_or_else(|| invalid("invalid goal availability"))
            })
            .transpose()?;
        if available == Some(false) && goal.is_some() {
            return Err(invalid("unavailable goal includes an objective"));
        }
        if available == Some(false) || (!strict && available.is_none() && goal.is_none()) {
            return Err(SessionError::ExecutionUnavailable {
                reason: "The runner could not confirm this session’s goal.".to_owned(),
            });
        }
        Ok(goal)
    }

    /// Sets the session's goal: `objective`, the token cap (`None` clears it) and, when given,
    /// whether it runs (`Some(true)`) or waits paused.
    ///
    /// # Errors
    ///
    /// [`SessionError::EmptyMessage`] for a blank objective; [`SessionError::InvalidIdentifier`];
    /// the write errors; [`SessionError::DeliveryUncertain`] for an unreadable acknowledgement.
    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    pub async fn set_session_goal(
        &self,
        session_id: &str,
        objective: &str,
        token_budget: Option<u64>,
        active: Option<bool>,
    ) -> Result<Option<SessionGoal>, SessionError> {
        let objective = objective.trim();
        if objective.is_empty() {
            return Err(SessionError::EmptyMessage);
        }
        let mut body = Map::new();
        body.insert("objective".into(), Value::String(objective.to_owned()));
        body.insert(
            "token_budget".into(),
            token_budget.map_or(Value::Null, Value::from),
        );
        if let Some(active) = active {
            body.insert("status".into(), Value::String(status_word(active).into()));
        }
        let result = self
            .write_goal(
                "PUT",
                &goal_path(session_id),
                session_id,
                Value::Object(body),
            )
            .await;
        self.dispatch();
        result
    }

    /// Pauses (`false`) or resumes (`true`) the session's goal.
    ///
    /// # Errors
    ///
    /// As [`Self::set_session_goal`], without the objective check.
    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    pub async fn set_session_goal_active(
        &self,
        session_id: &str,
        active: bool,
    ) -> Result<Option<SessionGoal>, SessionError> {
        let path = format!("{}/status", goal_path(session_id));
        let body = json!({"status": status_word(active)});
        let result = self.write_goal("PATCH", &path, session_id, body).await;
        self.dispatch();
        result
    }

    /// Clears the session's goal. Returns whether there was one.
    ///
    /// # Errors
    ///
    /// [`SessionError::InvalidIdentifier`]; the write errors;
    /// [`SessionError::DeliveryUncertain`] for an unreadable acknowledgement.
    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    pub async fn clear_session_goal(&self, session_id: &str) -> Result<bool, SessionError> {
        let result = async {
            validate_identifier(session_id)?;
            let path = goal_path(session_id);
            let response = self
                .write(self.prepare("DELETE", &path, &[], None)?)
                .await?;
            serde_json::from_slice::<Value>(&response.body)
                .ok()
                .and_then(|value| value.get("cleared").and_then(Value::as_bool))
                .ok_or_else(|| SessionError::DeliveryUncertain {
                    detail: format!("{path}: `cleared` is missing"),
                })
        }
        .await;
        self.dispatch();
        result
    }

    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    async fn write_goal(
        &self,
        method: &str,
        path: &str,
        session_id: &str,
        body: Value,
    ) -> Result<Option<SessionGoal>, SessionError> {
        validate_identifier(session_id)?;
        let value = self.write_json(method, path, &body).await?;
        decode_goal(&value).map_err(|detail| SessionError::DeliveryUncertain {
            detail: format!("unreadable {path} acknowledgement: {detail}"),
        })
    }
}

impl<T: HttpTransport> ClientCore<T> {
    /// Tells `session_id`'s terminal that its `/btw` answer was closed here, so the terminal's
    /// own overlay closes too (`external_btw_dismiss`).
    ///
    /// # Errors
    ///
    /// [`SessionError::InvalidIdentifier`] before any request; the write errors.
    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    pub async fn dismiss_quick_answer(&self, session_id: &str) -> Result<(), SessionError> {
        let result = async {
            validate_identifier(session_id)?;
            let path = format!("/v1/sessions/{session_id}/events");
            let body = json!({ "type": "external_btw_dismiss", "data": {} });
            self.write(self.prepare("POST", &path, &[], Some(&body))?)
                .await
                .map(|_| ())
        }
        .await;
        self.dispatch();
        result
    }
}

const fn status_word(active: bool) -> &'static str {
    if active { "active" } else { "paused" }
}

#[cfg(test)]
#[path = "session_tools_tests.rs"]
mod tests;
