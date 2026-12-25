//! The composer's session tools, as the web's Add (+) menu has them: side chats, Codex plan mode and the session goal.

use std::collections::BTreeMap;

use serde_json::{Map, Value, json};

use super::create::FirstMessage;
use super::events::SendPayload;
use super::json::{as_object, opt_u64, put_opt, req_str};
use super::requests::{malformed, session_path, uncertain, uncertain_ack, validate_identifier};
use super::sessions::decode_snapshot_value;
use super::{ClientCore, SessionError, lock};
use crate::http::HttpTransport;
use crate::macros::{pub_enums, pub_structs};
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
const CODEX_NICKNAME_LABEL: &str = "omnigent.codex_native.agent_nickname";
const CLOSED_LABEL: &str = "omnigent.closed";
const SIDE_CHAT_RESUME_LABEL: &str = "omnigent.codex_native.side_chat_resume";
const WRAPPER_LABEL: &str = "omnigent.wrapper";
const CODEX_NATIVE_WRAPPER: &str = "codex-native-ui";
const CODEX_SUBAGENT_WRAPPER: &str = "codex-native-ui-subagent";
const COLLABORATION_LABEL: &str = "omnigent.codex_native.collaboration_mode";
const PLAN: &str = "plan";

pub_enums! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub enum SideChatDelivery => "How a side chat's first message reaches an agent." {
        ForkThenSend => "The server forks the conversation and the message goes to the fork ([`ClientCore::create_side_chat`]).",
        SendToParent { prefix: String => "What goes before the message, [`SIDE_CHAT_COMMAND_PREFIX`]." } => "`prefix` and the message go to the session itself: its agent forks its own thread and reports the side chat as a new child.",
    }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct SideChatStart => "How a side chat starts: as a draft in a tab of its own, whatever the harness." {
        pub draft: String => "The composer's starting text, empty or a quote.",
        pub delivery: SideChatDelivery => "How the first message sent from it is delivered.",
    }
    #[derive(Debug, Clone, Default, PartialEq, Eq)] pub struct SideChatConfig => "The model and effort a new side chat starts on (web `SideChatModelSettings`); `None` keeps what the session it forks runs." {
        pub model_override: Option<String> => "The model.",
        pub reasoning_effort: Option<String> => "The reasoning effort.",
    }
    #[derive(Debug, Clone, PartialEq)] pub struct CreatedSideChat => "A side chat created by its first message." {
        pub session_id: String => "The side chat session.",
        pub first_message: FirstMessage => "The first message's outcome.",
    }
}

pub_enums! {
    #[derive(Debug, Clone, PartialEq)] pub enum StartedSideChat => "What a side chat's first message did ([`ClientCore::start_side_chat`])." {
        Created(CreatedSideChat) => "The server forked the side chat.",
        AwaitingFork => "The session's agent took the question and forks the side chat itself: it is the next child the session reports.",
    }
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

/// How a side chat of a session on `harness` starts, with a `quote` (text selected in the transcript) quoted in its composer.
#[must_use]
pub fn side_chat_start(harness: Option<&str>, quote: Option<&str>) -> SideChatStart {
    SideChatStart {
        draft: quote
            .map(|quote| reply_quote("", quote))
            .unwrap_or_default(),
        delivery: side_chat_delivery(harness),
    }
}

/// Whether `text`, sent as a message to a session on `harness`, asks its agent to fork a side chat (the server's `side_chat_question_from_text`).
#[must_use]
pub fn message_forks_side_chat(harness: Option<&str>, text: &str) -> bool {
    let SideChatDelivery::SendToParent { prefix } = side_chat_delivery(harness) else {
        return false;
    };
    text.trim_start()
        .strip_prefix(prefix.as_str())
        .is_some_and(|question| !question.trim().is_empty())
}

/// Whether a session offers side chats to its viewer (web `supportsSideChat` with `useCanStartSideChat`): its harness is known and the server allows it.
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

/// Whether a session's labels, read through `label`, make it a side chat: a server fork, or the Codex runner's `/side` fork, which is listed as a sub-agent (server `is_side_chat_child`).
#[must_use]
pub fn is_side_chat<'a>(label: impl Fn(&str) -> Option<&'a str>) -> bool {
    label(CODEX_NICKNAME_LABEL) == Some(SIDE_CHAT_TITLE)
        || label(SIDE_CHAT_SOURCE_LABEL).is_some_and(|id| !id.is_empty())
        || label(SIDE_CHAT_LABEL) == Some("1")
}

/// Whether a session's labels, read through `label`, say it takes no more messages.
#[must_use]
pub fn is_closed<'a>(label: impl Fn(&str) -> Option<&'a str>) -> bool {
    let resumable = label(WRAPPER_LABEL) == Some(CODEX_SUBAGENT_WRAPPER)
        && label(CODEX_NICKNAME_LABEL) == Some(SIDE_CHAT_TITLE)
        && label(SIDE_CHAT_RESUME_LABEL) == Some("true");
    label(CLOSED_LABEL) == Some("true") && !resumable
}

/// When a server-forked side chat began: the history it copied from its parent was created before it.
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

pub_enums! {
    #[derive(Debug, Clone, PartialEq, Eq)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum GoalControl => "How a session takes a goal." {
        Managed => "Through the goal endpoints, with progress and pause.",
        Command { backend: String => "The agent that runs the goal." } => "As a `/goal <condition>` message to `backend` (\"Claude\", \"Codex\").",
    }
}

pub use omnigent_protocol::goal::{SessionGoal, SessionGoalObservation};

/// Whether Codex plan mode applies to a session (`None` when it does not) and whether it is on.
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
    match crate::config::session::native_goal_source(harness, wrapper) {
        Some("codex-native") => return Some(GoalControl::Managed),
        Some("claude-native") => {
            return Some(GoalControl::Command {
                backend: "Claude".to_owned(),
            });
        }
        _ => {}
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
#[cfg_attr(feature = "uniffi", uniffi::export)]
pub fn goal_command(condition: &str) -> Option<String> {
    let condition = condition.trim();
    (!condition.is_empty()).then(|| format!("{GOAL_COMMAND_PREFIX}{condition}"))
}

/// `draft` with `selection` quoted after it as a Markdown block quote, then an empty paragraph to type the reply in (web `appendReplyQuote`, serialized).
#[must_use]
#[cfg_attr(feature = "uniffi", uniffi::export)]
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

fn decode_goal(value: &Value) -> Result<Option<SessionGoal>, String> {
    let object = as_object(value, "goal response")?;
    let goal = object.get("goal").ok_or("`goal` is missing")?;
    if goal.is_null() {
        return Ok(None);
    }
    let goal = as_object(goal, "goal")?;
    Ok(Some(SessionGoal {
        objective: req_str(goal, "objective")?,
        status: req_str(goal, "status")?,
        token_budget: opt_u64(goal, "token_budget")?,
        tokens_used: opt_u64(goal, "tokens_used")?.unwrap_or_default(),
        time_used_seconds: opt_u64(goal, "time_used_seconds")?.unwrap_or_default(),
    }))
}

impl<T: HttpTransport> ClientCore<T> {
    /// The first page of side chats the server lets this viewer discover for the parent.
    /// # Errors
    /// Returns session read errors or a malformed list.
    pub async fn list_side_chats(&self, parent_id: &str) -> Result<Vec<String>, SessionError> {
        let epoch = lock(&self.state).epoch;
        let path = session_path(parent_id, "/side_chats")?;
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

    /// Sends a new side chat's first message, `text`, the way the harness of `source_id` takes it ([`side_chat_start`]): by forking on the server and sending to the fork, or by asking the session's own agent to fork.
    /// # Errors
    /// As [`Self::create_side_chat`].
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
            SideChatDelivery::SendToParent { prefix } => dispatched!(self, {
                if text.trim().is_empty() {
                    return Err(SessionError::EmptyMessage);
                }
                validate_identifier(source_id)?;
                let command = format!("{prefix}{text}");
                self.post_message(source_id, &command, &SendPayload::Message, &[], true, None)
                    .await
                    .map(|_| StartedSideChat::AwaitingFork)
            }),
        }
    }

    /// Creates a side chat of `source_id` on the server, on `config`'s model and effort, and sends `text` as its first message (web `createSideChat`).
    /// # Errors
    /// [`SessionError::EmptyMessage`] and [`SessionError::InvalidIdentifier`] before any request; the read and write errors; [`SessionError::ExecutionUnavailable`] when the session's runner is gone and cannot be relaunched; [`SessionError::DeliveryUncertain`] when the fork may exist or the binding's acknowledgement is unreadable.
    pub async fn create_side_chat(
        &self,
        source_id: &str,
        text: &str,
        config: &SideChatConfig,
    ) -> Result<CreatedSideChat, SessionError> {
        dispatched!(self, {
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
        })
    }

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
        put_opt(
            &mut body,
            "model_override",
            config.model_override.clone().map(Value::String),
        );
        put_opt(
            &mut body,
            "reasoning_effort",
            config.reasoning_effort.clone().map(Value::String),
        );
        let acknowledgement = self.write_json("POST", &fork, &Value::Object(body)).await?;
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
            let bound = decode_snapshot_value(binding).map_err(uncertain_ack(&path))?;
            lock(&self.state).accept_projection(&bound.projection, epoch)?;
        }
        Ok(receipt.session_id)
    }

    /// Turns Codex plan mode on or off for `session_id`.
    /// # Errors
    /// [`SessionError::InvalidIdentifier`] before any request; the write errors; [`SessionError::DeliveryUncertain`] for an unreadable acknowledgement.
    pub async fn set_plan_mode(&self, session_id: &str, on: bool) -> Result<bool, SessionError> {
        dispatched!(self, {
            let path = session_path(session_id, "")?;
            let mode = if on { PLAN } else { "default" };
            let acknowledgement = self
                .write_json("PATCH", &path, &json!({"collaboration_mode": mode}))
                .await?;
            let decoded = decode_snapshot_value(acknowledgement).map_err(uncertain_ack(&path))?;
            lock(&self.state).request_rehydration(session_id);
            Ok(decoded
                .snapshot
                .labels
                .value()
                .and_then(|labels| labels.get(COLLABORATION_LABEL))
                .is_some_and(|mode| mode == PLAN))
        })
    }

    /// The session's goal, or `None` when it has none.
    /// # Errors
    /// [`SessionError::InvalidIdentifier`] before any request; the read errors; [`SessionError::MalformedResponse`].
    pub async fn session_goal(
        &self,
        session_id: &str,
    ) -> Result<Option<SessionGoal>, SessionError> {
        self.refresh_session_goal(session_id, true).await
    }

    /// Reads goal availability without waking the session.
    /// # Errors
    /// Returns the read error or an unavailable result when the harness cannot confirm its state.
    pub async fn refresh_session_goal(
        &self,
        session_id: &str,
        strict: bool,
    ) -> Result<Option<SessionGoal>, SessionError> {
        dispatched!(self, {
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
            let err = malformed(&path);
            let goal = decode_goal(&value).map_err(&err)?;
            let available = value
                .get("available")
                .map(|v| {
                    v.as_bool()
                        .ok_or_else(|| err("invalid goal availability".into()))
                })
                .transpose()?;
            if available == Some(false) && goal.is_some() {
                return Err(err("unavailable goal includes an objective".into()));
            }
            if available == Some(false) || (!strict && available.is_none() && goal.is_none()) {
                return Err(SessionError::ExecutionUnavailable {
                    reason: "The runner could not confirm this session’s goal.".to_owned(),
                });
            }
            Ok(goal)
        })
    }

    /// Sets the session's goal: `objective`, the token cap (`None` clears it) and, when given, whether it runs (`Some(true)`) or waits paused.
    /// # Errors
    /// [`SessionError::EmptyMessage`] for a blank objective; [`SessionError::InvalidIdentifier`]; the write errors; [`SessionError::DeliveryUncertain`] for an unreadable acknowledgement.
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
        put_opt(
            &mut body,
            "status",
            active.map(|a| Value::String(status_word(a).into())),
        );
        self.write_goal(
            "PUT",
            &goal_path(session_id),
            session_id,
            &Value::Object(body),
        )
        .await
    }

    /// Pauses (`false`) or resumes (`true`) the session's goal.
    /// # Errors
    /// As [`Self::set_session_goal`], without the objective check.
    pub async fn set_session_goal_active(
        &self,
        session_id: &str,
        active: bool,
    ) -> Result<Option<SessionGoal>, SessionError> {
        let path = format!("{}/status", goal_path(session_id));
        self.write_goal(
            "PATCH",
            &path,
            session_id,
            &json!({"status": status_word(active)}),
        )
        .await
    }

    /// Clears the session's goal.
    /// # Errors
    /// [`SessionError::InvalidIdentifier`]; the write errors; [`SessionError::DeliveryUncertain`] for an unreadable acknowledgement.
    pub async fn clear_session_goal(&self, session_id: &str) -> Result<bool, SessionError> {
        validate_identifier(session_id)?;
        let path = goal_path(session_id);
        let response = self.write(self.prepare("DELETE", &path, &[], None)?).await;
        self.dispatch();
        serde_json::from_slice::<Value>(&response?.body)
            .ok()
            .and_then(|value| value.get("cleared").and_then(Value::as_bool))
            .ok_or_else(|| uncertain(format!("{path}: `cleared` is missing")))
    }

    async fn write_goal(
        &self,
        method: &str,
        path: &str,
        session_id: &str,
        body: &Value,
    ) -> Result<Option<SessionGoal>, SessionError> {
        validate_identifier(session_id)?;
        self.write_acked(method, path, body, decode_goal).await
    }

    /// Tells `session_id`'s terminal that its `/btw` answer was closed here, so the terminal's own overlay closes too (`external_btw_dismiss`).
    /// # Errors
    /// [`SessionError::InvalidIdentifier`] before any request; the write errors.
    pub async fn dismiss_quick_answer(&self, session_id: &str) -> Result<(), SessionError> {
        let body = json!({ "type": "external_btw_dismiss", "data": {} });
        self.write_empty("POST", &session_path(session_id, "/events")?, Some(&body))
            .await
    }
}

const fn status_word(active: bool) -> &'static str {
    if active { "active" } else { "paused" }
}

#[cfg(test)]
#[path = "session_tools_tests.rs"]
mod tests;
