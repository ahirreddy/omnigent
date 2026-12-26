//! The composer's session tools: side chats, Codex plan mode and the session goal.

use std::collections::BTreeMap;

use serde_json::{Value, json};

use super::create::FirstMessage;
use super::events::SendPayload;
use super::json::Obj;
use super::requests::{
    malformed, malformed_detail, session_path, uncertain, uncertain_ack, validate_identifier,
};
use super::sessions::decode_snapshot_value;
use super::{SessionError, lock};
use crate::terminal::OWNER_LEVEL;

pub use omnigent_protocol::goal::{SessionGoal, SessionGoalObservation};

pub const SIDE_CHAT_COMMAND_PREFIX: &str = "/side ";
pub const GOAL_COMMAND_PREFIX: &str = "/goal ";
pub const SIDE_CHAT_TITLE: &str = "Side chat";
const SIDE_CHAT_DISCONNECTED: &str =
    "This session is disconnected. Reconnect it before starting a side chat.";
const CODEX_NATIVE_HARNESS: &str = "codex-native";
pub const SIDE_CHAT_LABEL: &str = "omnigent.side_chat";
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

client_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum SideChatDelivery { ForkThenSend, SendToParent }
    #[derive(Debug, Clone, PartialEq)] pub enum StartedSideChat { Created(CreatedSideChat), AwaitingFork }
    #[derive(Debug, Clone, PartialEq, Eq)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum GoalControl {
        Managed, Command { backend: String },
    }
}
client_records! {
    [Clone, PartialEq, Eq] uniffi pub struct SideChatStart { draft: String, delivery: SideChatDelivery }
    [Clone, Default, PartialEq, Eq] pub struct SideChatConfig { model_override: Option<String>, reasoning_effort: Option<String> }
    [Clone, PartialEq] pub struct CreatedSideChat { session_id: String, first_message: FirstMessage }
}
fns! {
    fn side_chat_delivery(harness: Option<&str>) -> SideChatDelivery =>
        if harness == Some(CODEX_NATIVE_HARNESS) { SideChatDelivery::SendToParent }
        else { SideChatDelivery::ForkThenSend };
    #[must_use] #[cfg_attr(feature = "uniffi", uniffi::export)]
    #[allow(clippy::needless_pass_by_value, reason = "UniFFI exported functions receive owned Option<String>")]
    pub fn side_chat_start(harness: Option<String>, quote: Option<String>) -> SideChatStart =>
        SideChatStart { draft: quote.as_deref().map(|q| reply_quote("", q)).unwrap_or_default(), delivery: side_chat_delivery(harness.as_deref()) };
    #[must_use] #[cfg_attr(feature = "uniffi", uniffi::export)]
    #[allow(clippy::needless_pass_by_value, reason = "UniFFI exported functions receive owned Option<String>")]
    pub fn message_forks_side_chat(harness: Option<String>, text: &str) -> bool =>
        side_chat_delivery(harness.as_deref()) == SideChatDelivery::SendToParent
            && text.trim_start().strip_prefix(SIDE_CHAT_COMMAND_PREFIX).is_some_and(|q| !q.trim().is_empty());
    #[must_use] #[cfg_attr(feature = "uniffi", uniffi::export)]
    #[allow(clippy::needless_pass_by_value, reason = "UniFFI exported functions receive owned Option<String>")]
    pub fn offers_side_chat(harness: Option<String>, side_chat_allowed: Option<bool>, permission_level: Option<i64>) -> bool =>
        harness.as_deref().is_some_and(|h| !h.is_empty()) && side_chat_allowed.unwrap_or_else(|| permission_level.is_none_or(|l| l >= OWNER_LEVEL));
    #[must_use] pub fn side_chat_source_id(labels: &BTreeMap<String, String>) -> Option<&str> =>
        labels.get(SIDE_CHAT_SOURCE_LABEL)
            .or_else(|| (labels.get(SIDE_CHAT_LABEL).map(String::as_str) == Some("1")).then(|| labels.get(FORK_SOURCE_LABEL)).flatten())
            .map(String::as_str).filter(|id| !id.is_empty());
    #[must_use] pub fn is_side_chat<'a>(label: impl Fn(&str) -> Option<&'a str>) -> bool =>
        label(CODEX_NICKNAME_LABEL) == Some(SIDE_CHAT_TITLE)
            || label(SIDE_CHAT_SOURCE_LABEL).is_some_and(|id| !id.is_empty())
            || label(SIDE_CHAT_LABEL) == Some("1");
    #[must_use] pub fn is_closed<'a>(label: impl Fn(&str) -> Option<&'a str>) -> bool => {
        let resumable = label(WRAPPER_LABEL) == Some(CODEX_SUBAGENT_WRAPPER)
            && label(CODEX_NICKNAME_LABEL) == Some(SIDE_CHAT_TITLE)
            && label(SIDE_CHAT_RESUME_LABEL) == Some("true");
        label(CLOSED_LABEL) == Some("true") && !resumable
    };
    #[must_use] pub fn side_chat_inherited_before(labels: Option<&BTreeMap<String, String>>, harness: Option<&str>, created_at: i64) -> Option<i64> => {
        let forked = labels.is_some_and(|l| l.get(SIDE_CHAT_LABEL).map(String::as_str) == Some("1"));
        (forked && harness != Some(CODEX_NATIVE_HARNESS)).then_some(created_at)
    };
    #[must_use] #[cfg_attr(feature = "uniffi", uniffi::export)]
    #[allow(clippy::needless_pass_by_value, reason = "UniFFI exported functions receive owned Option<String>")]
    pub fn codex_plan_mode(wrapper: Option<String>, collaboration_mode: Option<String>) -> Option<bool> =>
        (wrapper.as_deref() == Some(CODEX_NATIVE_WRAPPER)).then(|| collaboration_mode.as_deref().is_some_and(|m| m.eq_ignore_ascii_case(PLAN)));
    #[must_use] #[cfg_attr(feature = "uniffi", uniffi::export)]
    #[allow(clippy::needless_pass_by_value, reason = "UniFFI exported functions receive owned Option<String>")]
    pub fn goal_control(wrapper: Option<String>, harness: Option<String>, agent_name: Option<String>, parent_id: Option<String>) -> Option<GoalControl> => {
        match crate::config::session::native_goal_source(harness.as_deref(), wrapper.as_deref()) {
            Some("codex-native") => return Some(GoalControl::Managed),
            Some("claude-native") => return Some(GoalControl::Command { backend: "Claude".to_owned() }),
            _ => {}
        }
        let polly = parent_id.as_deref().is_none_or(str::is_empty) && agent_name.as_deref().is_some_and(|n| n.eq_ignore_ascii_case("polly"));
        let backend = match harness.as_deref() { Some("claude-sdk") => "Claude", Some("codex") => "Codex", _ => return None };
        polly.then(|| GoalControl::Command { backend: backend.to_owned() })
    };
    #[must_use] #[cfg_attr(feature = "uniffi", uniffi::export)]
    pub fn goal_command(condition: &str) -> Option<String> => {
        let condition = condition.trim();
        (!condition.is_empty()).then(|| format!("{GOAL_COMMAND_PREFIX}{condition}"))
    };
    #[must_use] #[cfg_attr(feature = "uniffi", uniffi::export)]
    pub fn reply_quote(draft: &str, selection: &str) -> String => {
        let selection = selection.replace("\r\n", "\n").replace('\r', "\n");
        let selection = selection.trim_matches('\n');
        if selection.trim().is_empty() { return draft.to_owned(); }
        let quote = selection.lines().map(|l| format!("> {l}")).collect::<Vec<_>>().join("\n");
        let trailing = draft.len() - draft.trim_end_matches('\n').len();
        let separator = if draft.is_empty() { "" } else { "\n\n".get(trailing.min(2)..).unwrap_or_default() };
        format!("{draft}{separator}{quote}\n\n")
    };
    fn goal_path(session_id: &str) -> String => format!("/v1/sessions/{session_id}/codex_goal");
    fn decode_goal(value: &Value) -> Result<Option<SessionGoal>, String> => {
        let goal = Obj::of(value, "goal response")?.get("goal").ok_or("`goal` is missing")?;
        if goal.is_null() { return Ok(None); }
        let goal = Obj::of(goal, "goal")?;
        Ok(Some(SessionGoal::new(
            goal.req_str("objective")?, goal.req_str("status")?, goal.opt_u64("token_budget")?,
            goal.u64("tokens_used")?, goal.u64("time_used_seconds")?,
        )))
    };
    const fn status_word(active: bool) -> &'static str => if active { "active" } else { "paused" };
}
client_methods! {
    pub async fn list_side_chats(&self, parent_id: &str) -> Vec<String> => {
        let epoch = lock(&self.state).epoch;
        let path = session_path(parent_id, "/side_chats")?;
        let value = match self.get_json(&path, &[("limit", "20".into())]).await {
            Err(SessionError::HttpStatus { status: 404 }) => return Ok(Vec::new()),
            result => result?,
        };
        let bad = || malformed_detail(format!("{path}: expected a list of side chat ids"));
        let rows = value.get("data").and_then(Value::as_array).ok_or_else(bad)?;
        let mut children = Vec::new();
        for row in rows.iter().take(20) {
            let id = row.get("id").and_then(Value::as_str).ok_or_else(bad)?;
            validate_identifier(id)?;
            if id != parent_id && !children.iter().any(|existing| existing == id) { children.push(id.to_owned()); }
        }
        let mut state = lock(&self.state);
        if state.epoch != epoch || !state.is_connected() { return Err(SessionError::NotConnected); }
        for child in &children {
            state.routing.record_parent(child, parent_id);
            state.side_chats.insert(child.clone());
        }
        Ok(children)
    };
    pub async fn start_side_chat(&self, source_id: &str, harness: Option<&str>, text: &str, config: &SideChatConfig) -> StartedSideChat => match side_chat_delivery(harness) {
        SideChatDelivery::ForkThenSend => self.create_side_chat(source_id, text, config).await.map(StartedSideChat::Created),
        SideChatDelivery::SendToParent => dispatched!(self, {
            if text.trim().is_empty() { return Err(SessionError::EmptyMessage); }
            validate_identifier(source_id)?;
            self.post_message(source_id, &format!("{SIDE_CHAT_COMMAND_PREFIX}{text}"), &SendPayload::Message, &[], true, None).await.map(|_| StartedSideChat::AwaitingFork)
        }),
    };
    pub dispatched create_side_chat(&self, source_id: &str, text: &str, config: &SideChatConfig) -> CreatedSideChat => {
        if text.trim().is_empty() { return Err(SessionError::EmptyMessage); }
        validate_identifier(source_id)?;
        let session_id = self.fork_side_chat(source_id, config).await?;
        let first_message = match self.send(&session_id, text, false).await {
            Ok(sent) => FirstMessage::Sent(sent),
            Err(error) => FirstMessage::Failed(error),
        };
        Ok(CreatedSideChat { session_id, first_message })
    };
    async fn fork_side_chat(&self, source_id: &str, config: &SideChatConfig) -> String => {
        let (mut decoded, _) = self.fetch_snapshot(source_id).await?;
        let source = &decoded.snapshot;
        let has_host = source.host_id.value().is_some_and(|id| !id.is_empty());
        let relaunchable = source.host_online.value() != Some(&false) || source.host_resumable.value() == Some(&true);
        if source.runner_online.value() == Some(&false) && has_host && relaunchable {
            self.write_json("POST", &format!("/v1/sessions/{source_id}/events"), &json!({"type": "retry_session", "data": {}})).await?;
            decoded = self.fetch_snapshot(source_id).await?.0;
        }
        let source = &decoded.snapshot;
        let runner_id = source.runner_id.value().filter(|id| !id.is_empty()).cloned();
        let runner_online = source.runner_online.value().copied();
        if runner_online == Some(false) || (runner_id.is_none() && runner_online != Some(true)) {
            return Err(SessionError::ExecutionUnavailable { reason: SIDE_CHAT_DISCONNECTED.to_owned() });
        }
        let body = json_map!(
            "title" => SIDE_CHAT_TITLE, "side_chat" => true;
            "model_override" => config.model_override.as_ref(), "reasoning_effort" => config.reasoning_effort.as_ref(),
        );
        let ack = self.write_json("POST", &format!("/v1/sessions/{source_id}/fork"), &body).await?;
        let receipt = self.accept_fork(ack)?;
        lock(&self.state).side_chats.insert(receipt.session_id.clone());
        if let Some(runner_id) = runner_id {
            let path = format!("/v1/sessions/{}", receipt.session_id);
            let epoch = lock(&self.state).metadata_epoch(&receipt.session_id);
            let binding = self.write_json("PATCH", &path, &json!({"runner_id": runner_id})).await?;
            let bound = decode_snapshot_value(binding).map_err(uncertain_ack(&path))?;
            lock(&self.state).accept_projection(&bound.projection, epoch)?;
        }
        Ok(receipt.session_id)
    };
    pub dispatched set_plan_mode(&self, session_id: &str, on: bool) -> bool => {
        let path = session_path(session_id, "")?;
        let ack = self.write_json("PATCH", &path, &json!({"collaboration_mode": if on { PLAN } else { "default" }})).await?;
        let decoded = decode_snapshot_value(ack).map_err(uncertain_ack(&path))?;
        lock(&self.state).request_rehydration(session_id);
        Ok(decoded.snapshot.labels.value().and_then(|l| l.get(COLLABORATION_LABEL)).is_some_and(|m| m == PLAN))
    };
    pub dispatched refresh_session_goal(&self, session_id: &str, strict: bool) -> Option<SessionGoal> => {
        validate_identifier(session_id)?;
        let path = goal_path(session_id);
        let mut request = self.prepare("GET", &path, &[], None)?;
        if strict { request.request.headers.push(crate::http::HttpHeader::new("X-Omnigent-Codex-Goal-Read", "strict")); }
        let value = self.read_json(request, &path).await?;
        let err = malformed(&path);
        let goal = decode_goal(&value).map_err(&err)?;
        let available = value.get("available").map(|v| v.as_bool().ok_or_else(|| err("invalid goal availability".into()))).transpose()?;
        if available == Some(false) && goal.is_some() { return Err(err("unavailable goal includes an objective".into())); }
        if available == Some(false) || (!strict && available.is_none() && goal.is_none()) {
            return Err(SessionError::ExecutionUnavailable { reason: "The runner could not confirm this session’s goal.".to_owned() });
        }
        Ok(goal)
    };
    pub async fn set_session_goal(&self, session_id: &str, objective: &str, token_budget: Option<u64>, active: Option<bool>) -> Option<SessionGoal> => {
        let objective = objective.trim();
        if objective.is_empty() { return Err(SessionError::EmptyMessage); }
        let body = json_map!("objective" => objective, "token_budget" => token_budget; "status" => active.map(status_word));
        self.write_goal("PUT", &goal_path(session_id), session_id, &body).await
    };
    pub async fn set_session_goal_active(&self, session_id: &str, active: bool) -> Option<SessionGoal> =>
        self.write_goal("PATCH", &format!("{}/status", goal_path(session_id)), session_id, &json!({"status": status_word(active)})).await;
    pub async fn clear_session_goal(&self, session_id: &str) -> bool => {
        validate_identifier(session_id)?;
        let path = goal_path(session_id);
        let response = dispatch!(self, self.write(self.prepare("DELETE", &path, &[], None)?).await);
        serde_json::from_slice::<Value>(&response?.body).ok()
            .and_then(|v| v.get("cleared").and_then(Value::as_bool))
            .ok_or_else(|| uncertain(format!("{path}: `cleared` is missing")))
    };
    async fn write_goal(&self, method: &str, path: &str, session_id: &str, body: &Value) -> Option<SessionGoal> => {
        validate_identifier(session_id)?;
        self.write_acked(method, path, body, decode_goal).await
    };
    pub async fn dismiss_quick_answer(&self, session_id: &str) -> () =>
        self.write_empty("POST", &session_path(session_id, "/events")?, Some(&json!({ "type": "external_btw_dismiss", "data": {} }))).await;
}
