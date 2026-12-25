//! `WS /v1/sessions/updates` codec and connection state machine.

use serde_json::{Map, Value};
use thiserror::Error;

use super::backoff::{JitterSource, Retry, RetryConfig, RetryDecision};
use super::host::{ConnectionFailure, SocketEnd, SocketMessage};
use super::link::{AttemptId, ConnectionState, Ids, LinkError, TimerKind, TimerToken};
use crate::http::TransportError;
use crate::macros::{build, lut, methods, pub_consts, pub_enums, pub_structs};
pub_consts! {
    pub const MAX_WATCHED_SESSIONS: usize = 500 => "The server's watch-set cap (`_SESSION_UPDATES_MAX_WATCHED`).";
    pub const CLIENT_CLOSE_CODE: u16 = 1001 => "WebSocket close code the client sends when it stops or abandons a socket (\"going away\").";
}
pub_enums! {
    #[derive(Debug, Clone, PartialEq, Eq, Error)] pub enum WatchError {
        #[error("watching {requested} sessions exceeds the server limit of {limit}")] LimitExceeded { requested: usize, limit: usize },
        #[error("invalid session id {id:?}")] InvalidSessionId { id: String },
    }
    #[derive(Clone, Copy, PartialEq, Eq)] enum WatchSnapshot { Full, Added }
}
pub_structs! {
    /// A validated, de-duplicated set of watched session ids, kept in first-seen order.
    #[derive(Debug, Clone, PartialEq, Eq, Default)] pub struct WatchSet { ids: Vec<String> }
    /// One session row from a `snapshot` or `changed` frame.
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct SessionRow { id: String, raw: Map<String, Value> }
}
methods! {
    #[must_use] pub fn is_valid_session_id(id: &str) -> bool => "Whether `id` is a well-formed session id: non-empty `[A-Za-z0-9_-]`." {
        !id.is_empty() && id.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'_' || b == b'-')
    }
}
impl WatchSet {
    /// Validates `ids`.
    /// # Errors
    /// [`WatchError::LimitExceeded`] when more than [`MAX_WATCHED_SESSIONS`] distinct ids remain.
    pub fn new<I, S>(ids: I) -> Result<Self, WatchError>
    where
        I: IntoIterator<Item = S>,
        S: Into<String>,
    {
        let mut unique: Vec<String> = Vec::new();
        for id in ids {
            let id = id.into();
            if !unique.contains(&id) {
                unique.push(id);
            }
        }
        if unique.len() > MAX_WATCHED_SESSIONS {
            return Err(WatchError::LimitExceeded {
                requested: unique.len(),
                limit: MAX_WATCHED_SESSIONS,
            });
        }
        if let Some(id) = unique.iter().find(|id| !is_valid_session_id(id)) {
            return Err(WatchError::InvalidSessionId { id: id.clone() });
        }
        Ok(Self { ids: unique })
    }
    methods! {
        #[must_use] pub fn ids(&self) -> &[String] => "The ids, in first-seen order." { &self.ids }
        #[must_use] pub const fn len(&self) -> usize => "The number of ids." { self.ids.len() }
        #[must_use] pub const fn is_empty(&self) -> bool => "Whether no session is watched." { self.ids.is_empty() }
        #[must_use] pub fn contains(&self, id: &str) -> bool => "Whether `id` is watched." { self.ids.iter().any(|w| w == id) }
        #[must_use] pub fn same_sessions(&self, other: &Self) -> bool => "Whether both sets watch the same sessions, in any order." { self.len() == other.len() && self.ids.iter().all(|id| other.contains(id)) }
        #[must_use] pub fn to_message(&self) -> String => "A `watch` message requesting a full snapshot on any server." { self.message(WatchSnapshot::Full) }
        fn message(&self, snapshot: WatchSnapshot) -> String {
            let mut m = Map::new();
            m.insert("type".to_owned(), Value::String("watch".to_owned()));
            m.insert("session_ids".to_owned(), Value::Array(self.ids.iter().cloned().map(Value::String).collect()));
            if snapshot == WatchSnapshot::Added { m.insert("snapshot".to_owned(), Value::String("added".to_owned())); }
            Value::Object(m).to_string()
        }
        fn insert(&mut self, id: &str) -> Result<bool, WatchError> {
            if self.contains(id) { return Ok(false); }
            if !is_valid_session_id(id) { return Err(WatchError::InvalidSessionId { id: id.to_owned() }); }
            if self.len() >= MAX_WATCHED_SESSIONS { return Err(WatchError::LimitExceeded { requested: self.len() + 1, limit: MAX_WATCHED_SESSIONS }); }
            self.ids.push(id.to_owned());
            Ok(true)
        }
        fn remove_all(&mut self, ids: &[String]) { self.ids.retain(|w| !ids.contains(w)); }
    }
}
impl SessionRow {
    methods! {
        pub fn decode(value: Value) -> Result<Self, String> => "Decodes one row.\n# Errors\nReturns a description when the row is not an object with a non-empty string `id`." {
            let Value::Object(raw) = value else { return Err("row is not a JSON object".to_owned()); };
            let id = lut! { raw.get("id"); Some(Value::String(id)) if !id.is_empty() => id.clone(); Some(o) => return Err(format!("row id is not a non-empty string: {o}")); None => return Err("row has no id".to_owned()); };
            Ok(Self { id, raw })
        }
        #[must_use] pub fn id(&self) -> &str => "The session id." { &self.id }
        #[must_use] pub const fn raw(&self) -> &Map<String, Value> => "The row as sent." { &self.raw }
        #[must_use] pub fn into_raw(self) -> Map<String, Value> => "The row as sent, by value." { self.raw }
    }
}
pub_enums! {
    #[derive(Debug, Clone, PartialEq, Eq, Error)] pub enum UpdatesError {
        #[error("binary frame is not UTF-8 (valid up to byte {valid_up_to})")] NotUtf8 { valid_up_to: usize },
        #[error("frame is not JSON: {message}")] NotJson { message: String },
        #[error("frame is not a JSON object with a string type")] MissingType,
        #[error("{frame_type} frame has no {field} array")] MissingField { frame_type: String, field: &'static str },
        #[error("{frame_type} frame element {index} is invalid: {message}")] InvalidElement { frame_type: String, index: usize, message: String },
    }
    #[derive(Debug, Clone, PartialEq, Eq)] pub enum UpdatesFrame {
        Snapshot { rows: Vec<SessionRow> }, Changed { rows: Vec<SessionRow> },
        Removed { ids: Vec<String> }, HostsChanged, ProjectsChanged, Heartbeat,
        Unknown { frame_type: String, raw: Map<String, Value> },
    }
}
impl UpdatesFrame {
    methods! {
        pub fn decode(text: &str) -> Result<Self, UpdatesError> => "Decodes a text frame.\n# Errors\nReturns an [`UpdatesError`] when the text is malformed." {
            let Value::Object(mut raw) = serde_json::from_str(text).map_err(|e| UpdatesError::NotJson { message: e.to_string() })? else { return Err(UpdatesError::MissingType); };
            let Some(Value::String(frame_type)) = raw.get("type").cloned() else { return Err(UpdatesError::MissingType); };
            Ok(lut! { frame_type.as_str();
                "snapshot" => Self::Snapshot { rows: decode_rows(&frame_type, raw.remove("items"))? };
                "changed" => Self::Changed { rows: decode_rows(&frame_type, raw.remove("items"))? };
                "removed" => Self::Removed { ids: decode_ids(&frame_type, raw.remove("ids"))? };
                "hosts_changed" => Self::HostsChanged; "projects_changed" => Self::ProjectsChanged; "heartbeat" => Self::Heartbeat;
                _ => Self::Unknown { frame_type, raw };
            })
        }
        pub fn decode_message(message: &SocketMessage) -> Result<Self, UpdatesError> => "Decodes any data frame.\n# Errors\nAs for [`Self::decode`], plus [`UpdatesError::NotUtf8`]." {
            lut! { message;
                SocketMessage::Text(text) => Self::decode(text);
                SocketMessage::Binary(bytes) => Self::decode(std::str::from_utf8(bytes).map_err(|e| UpdatesError::NotUtf8 { valid_up_to: e.valid_up_to() })?);
            }
        }
    }
}
methods! {
    fn payload_array(frame_type: &str, field: &'static str, value: Option<Value>) -> Result<Vec<Value>, UpdatesError> {
        lut! { value; Some(Value::Array(vs)) => Ok(vs); _ => Err(UpdatesError::MissingField { frame_type: frame_type.to_owned(), field }); }
    }
    fn decode_rows(frame_type: &str, value: Option<Value>) -> Result<Vec<SessionRow>, UpdatesError> {
        payload_array(frame_type, "items", value)?.into_iter().enumerate()
            .map(|(index, row)| SessionRow::decode(row).map_err(|message| UpdatesError::InvalidElement { frame_type: frame_type.to_owned(), index, message })).collect()
    }
    fn decode_ids(frame_type: &str, value: Option<Value>) -> Result<Vec<String>, UpdatesError> {
        payload_array(frame_type, "ids", value)?.into_iter().enumerate().map(|(index, id)| lut! { id;
            Value::String(id) => Ok(id);
            other => Err(UpdatesError::InvalidElement { frame_type: frame_type.to_owned(), index, message: format!("id is not a string: {other}") });
        }).collect()
    }
}
pub_structs! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq)] pub struct UpdatesConfig { pub retry: RetryConfig, pub silence_timeout_ms: u64, pub stale_after_ms: u64 }
    #[derive(Debug, Clone)] struct SocketAttempt { id: AttemptId, opened: bool, live_at_ms: Option<u64>, last_activity_ms: u64, watchdog: Option<TimerToken> }
    /// Pure state machine for the session-updates socket.
    #[derive(Debug, Clone)] pub struct SessionUpdates<J> {
        config: UpdatesConfig, jitter: J, ids: Ids, retry: Retry, state: ConnectionState,
        watch: WatchSet, attempt: Option<SocketAttempt>, reconnect_timer: Option<TimerToken>, ever_live: bool,
    }
}
impl Default for UpdatesConfig {
    fn default() -> Self {
        build! { Self { retry: RetryConfig::default(), silence_timeout_ms: 70_000, stale_after_ms: 45_000 } }
    }
}
pub_enums! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub enum UpdatesInput {
        Start, Resume, Stop,
        ConnectFailed { attempt: AttemptId, error: TransportError },
        Opened { attempt: AttemptId },
        Message { attempt: AttemptId, message: SocketMessage },
        Ended { attempt: AttemptId, end: SocketEnd },
        SendFailed { attempt: AttemptId, error: TransportError },
        TimerFired { token: TimerToken },
    }
    #[derive(Debug, Clone, PartialEq, Eq)] pub enum UpdatesOutput {
        Connect { attempt: AttemptId }, Send { attempt: AttemptId, text: String },
        Close { attempt: AttemptId, code: u16, reason: String },
        ScheduleTimer { token: TimerToken, delay_ms: u64 }, CancelTimer { token: TimerToken },
        StateChanged { state: ConnectionState }, Live { attempt: AttemptId, resumed: bool },
        Frame { frame: UpdatesFrame }, DiscoveryNotWatched { ids: Vec<String>, error: WatchError },
    }
}
impl<J: JitterSource> SessionUpdates<J> {
    /// Replaces the watch set.
    /// # Errors
    /// See [`WatchSet::new`].
    pub fn set_watch<I, S>(&mut self, ids: I) -> Result<Vec<UpdatesOutput>, WatchError>
    where
        I: IntoIterator<Item = S>,
        S: Into<String>,
    {
        let watch = WatchSet::new(ids)?;
        if watch.same_sessions(&self.watch) {
            return Ok(Vec::new());
        }
        self.watch = watch;
        let mut out = Vec::new();
        self.send_watch(WatchSnapshot::Added, &mut out);
        Ok(out)
    }
    methods! {
        pub fn new(config: UpdatesConfig, jitter: J) -> Self => "An idle machine with an empty watch set." {
            build! { Self { config, jitter, ids: Ids::default(), retry: Retry::new(config.retry), state: ConnectionState::Idle, watch: WatchSet::default(), attempt: None, reconnect_timer: None, ever_live: false } }
        }
        #[must_use] pub const fn state(&self) -> &ConnectionState => "The current public state." { &self.state }
        #[must_use] pub const fn watch(&self) -> &WatchSet => "The current watch set, including discovered sessions." { &self.watch }
        #[must_use] pub fn current_attempt(&self) -> Option<AttemptId> => "The attempt in flight, if any." { self.attempt.as_ref().map(|a| a.id) }
        pub fn handle(&mut self, now_ms: u64, input: UpdatesInput) -> Vec<UpdatesOutput> => "Applies one input at `now_ms` and returns the work it causes, in order." {
            let mut out = Vec::new();
            lut! { input;
                UpdatesInput::Start => self.start(now_ms, &mut out);
                UpdatesInput::Resume => self.resume(now_ms, &mut out);
                UpdatesInput::Stop => self.stop(&mut out);
                UpdatesInput::ConnectFailed { attempt, error } if self.is_current(attempt) => self.lose(now_ms, LinkError::Connection(ConnectionFailure::Transport(error)), false, &mut out);
                UpdatesInput::Opened { attempt } if self.is_current(attempt) => self.on_opened(now_ms, &mut out);
                UpdatesInput::Message { attempt, message } if self.is_current(attempt) => self.on_message(now_ms, &message, &mut out);
                UpdatesInput::Ended { attempt, end } if self.is_current(attempt) => {
                    let error = lut! { end; SocketEnd::Closed { code, reason } => LinkError::SocketClosed { code, reason }; SocketEnd::HandshakeRejected { status } => LinkError::HttpStatus { status }; SocketEnd::Failed(f) => LinkError::Connection(f); };
                    self.lose(now_ms, error, false, &mut out);
                };
                UpdatesInput::SendFailed { attempt, error } if self.is_current(attempt) => self.lose(now_ms, LinkError::SendFailed(error), true, &mut out);
                UpdatesInput::TimerFired { token } => self.on_timer(now_ms, token, &mut out);
                _ => {};
            }
            out
        }
        fn is_current(&self, attempt: AttemptId) -> bool { self.current_attempt() == Some(attempt) }
        fn start(&mut self, now_ms: u64, out: &mut Vec<UpdatesOutput>) {
            if matches!(self.state, ConnectionState::Idle | ConnectionState::Closed | ConnectionState::Stopped | ConnectionState::Failed { .. }) {
                self.retry.reset();
                self.set_state(ConnectionState::Connecting, out);
                self.connect(now_ms, out);
            }
        }
        fn resume(&mut self, now_ms: u64, out: &mut Vec<UpdatesOutput>) {
            if let Some(token) = self.reconnect_timer.take() { out.push(UpdatesOutput::CancelTimer { token }); self.connect(now_ms, out); return; }
            if let Some(silent_ms) = self.attempt.as_ref().filter(|a| a.live_at_ms.is_some()).map(|a| now_ms.saturating_sub(a.last_activity_ms)).filter(|ms| *ms >= self.config.stale_after_ms) {
                self.lose(now_ms, LinkError::Stalled { silent_ms }, true, out);
                return;
            }
            self.start(now_ms, out);
        }
        fn stop(&mut self, out: &mut Vec<UpdatesOutput>) {
            self.end_attempt(Some("client stopped"), out);
            if let Some(token) = self.reconnect_timer.take() { out.push(UpdatesOutput::CancelTimer { token }); }
            self.set_state(ConnectionState::Stopped, out);
        }
        fn on_opened(&mut self, now_ms: u64, out: &mut Vec<UpdatesOutput>) {
            let Some(attempt) = self.attempt.as_mut() else { return; };
            if attempt.opened { return self.lose(now_ms, LinkError::HostContract { message: "opened was reported twice for one socket".to_owned() }, true, out); }
            (attempt.opened, attempt.last_activity_ms) = (true, now_ms);
            self.send_watch(WatchSnapshot::Full, out);
        }
        fn on_message(&mut self, now_ms: u64, message: &SocketMessage, out: &mut Vec<UpdatesOutput>) {
            let Some(attempt) = self.attempt.as_mut() else { return; };
            if !attempt.opened { return self.lose(now_ms, LinkError::HostContract { message: "a message arrived before the socket opened".to_owned() }, true, out); }
            attempt.last_activity_ms = now_ms;
            let frame = match UpdatesFrame::decode_message(message) {
                Ok(frame) => frame,
                Err(error) => return self.lose(now_ms, LinkError::MalformedFrame { message: error.to_string() }, true, out),
            };
            lut! { frame;
                UpdatesFrame::Heartbeat => {};
                UpdatesFrame::Snapshot { rows } => { self.mark_live(now_ms, out); self.emit_rows(rows, true, out); };
                UpdatesFrame::Changed { rows } => self.emit_rows(rows, false, out);
                UpdatesFrame::Removed { ids } => { self.watch.remove_all(&ids); out.push(UpdatesOutput::Frame { frame: UpdatesFrame::Removed { ids } }); };
                frame => out.push(UpdatesOutput::Frame { frame });
            }
        }
        fn emit_rows(&mut self, rows: Vec<SessionRow>, snapshot: bool, out: &mut Vec<UpdatesOutput>) {
            let discovered = self.discover(&rows, out);
            out.push(UpdatesOutput::Frame { frame: if snapshot { UpdatesFrame::Snapshot { rows } } else { UpdatesFrame::Changed { rows } } });
            if discovered { self.send_watch(WatchSnapshot::Added, out); }
        }
        fn discover(&mut self, rows: &[SessionRow], out: &mut Vec<UpdatesOutput>) -> bool {
            let (mut added, mut over_limit) = (false, Vec::new());
            for row in rows {
                lut! { self.watch.insert(row.id());
                    Ok(new) => added |= new;
                    Err(WatchError::LimitExceeded { .. }) => over_limit.push(row.id().to_owned());
                    Err(error) => out.push(UpdatesOutput::DiscoveryNotWatched { ids: vec![row.id().to_owned()], error });
                }
            }
            if !over_limit.is_empty() {
                let requested = self.watch.len() + over_limit.len();
                out.push(UpdatesOutput::DiscoveryNotWatched { ids: over_limit, error: WatchError::LimitExceeded { requested, limit: MAX_WATCHED_SESSIONS } });
            }
            added
        }
        fn on_timer(&mut self, now_ms: u64, token: TimerToken, out: &mut Vec<UpdatesOutput>) {
            if self.reconnect_timer == Some(token) { self.reconnect_timer = None; self.connect(now_ms, out); return; }
            let Some(attempt) = self.attempt.as_mut() else { return; };
            if attempt.watchdog != Some(token) { return; }
            attempt.watchdog = None;
            let silent_ms = now_ms.saturating_sub(attempt.last_activity_ms);
            if silent_ms >= self.config.silence_timeout_ms { self.lose(now_ms, LinkError::Stalled { silent_ms }, true, out); }
            else {
                let token = self.ids.timer(TimerKind::Watchdog);
                attempt.watchdog = Some(token);
                out.push(UpdatesOutput::ScheduleTimer { token, delay_ms: self.config.silence_timeout_ms - silent_ms });
            }
        }
        fn mark_live(&mut self, now_ms: u64, out: &mut Vec<UpdatesOutput>) {
            let Some(attempt) = self.attempt.as_mut() else { return; };
            if attempt.live_at_ms.is_some() { return; }
            attempt.live_at_ms = Some(now_ms);
            let id = attempt.id;
            self.retry.on_live();
            self.set_state(ConnectionState::Live, out);
            out.push(UpdatesOutput::Live { attempt: id, resumed: self.ever_live });
            self.ever_live = true;
        }
        fn send_watch(&self, snapshot: WatchSnapshot, out: &mut Vec<UpdatesOutput>) {
            if let Some(a) = self.attempt.as_ref().filter(|a| a.opened) { out.push(UpdatesOutput::Send { attempt: a.id, text: self.watch.message(snapshot) }); }
        }
        fn connect(&mut self, now_ms: u64, out: &mut Vec<UpdatesOutput>) {
            let (id, watchdog) = (self.ids.attempt(), self.ids.timer(TimerKind::Watchdog));
            self.attempt = Some(build! { SocketAttempt { id, opened: false, live_at_ms: None, last_activity_ms: now_ms, watchdog: Some(watchdog) } });
            out.push(UpdatesOutput::Connect { attempt: id });
            out.push(UpdatesOutput::ScheduleTimer { token: watchdog, delay_ms: self.config.silence_timeout_ms });
        }
        fn end_attempt(&mut self, close_reason: Option<&str>, out: &mut Vec<UpdatesOutput>) -> Option<u64> {
            let attempt = self.attempt.take()?;
            if let Some(reason) = close_reason { out.push(UpdatesOutput::Close { attempt: attempt.id, code: CLIENT_CLOSE_CODE, reason: reason.to_owned() }); }
            if let Some(token) = attempt.watchdog { out.push(UpdatesOutput::CancelTimer { token }); }
            attempt.live_at_ms
        }
        fn lose(&mut self, now_ms: u64, error: LinkError, close: bool, out: &mut Vec<UpdatesOutput>) {
            if self.attempt.is_none() { return; }
            let live_for_ms = self.end_attempt(close.then_some("client reconnecting"), out).map(|t| now_ms.saturating_sub(t));
            lut! { self.retry.after_loss(&error, live_for_ms, &mut self.jitter);
                RetryDecision::GiveUp => self.set_state(ConnectionState::Failed { error }, out);
                RetryDecision::Reconnect { delay_ms, failures } => {
                    self.set_state(ConnectionState::Reconnecting { reason: error, failures, delay_ms }, out);
                    if delay_ms == 0 { self.connect(now_ms, out); }
                    else { let token = self.ids.timer(TimerKind::Reconnect); self.reconnect_timer = Some(token); out.push(UpdatesOutput::ScheduleTimer { token, delay_ms }); }
                };
            }
        }
        fn set_state(&mut self, state: ConnectionState, out: &mut Vec<UpdatesOutput>) {
            if self.state != state { self.state = state.clone(); out.push(UpdatesOutput::StateChanged { state }); }
        }
    }
}
#[cfg(test)]
mod tests {
    use super::{ConnectionState as CS, LinkError as LE, UpdatesInput as I, UpdatesOutput as O, *};
    use crate::realtime::test_support::{FixedJitter, WsLine, ws_transcript};
    use crate::testing::{asserts, chk, eqs, for_cases};
    use serde_json::json;
    struct H(SessionUpdates<FixedJitter>, u64);
    impl H {
        methods! {
            fn new() -> Self { Self(SessionUpdates::new(UpdatesConfig::default(), FixedJitter(0)), 1_000) }
            fn run(&mut self, i: I) -> Vec<O> { self.0.handle(self.1, i) }
            fn id(&self) -> AttemptId { self.0.current_attempt().expect("attempt") }
            fn open(&mut self) -> Vec<O> { let attempt = self.id(); self.run(I::Opened { attempt }) }
            fn tick(&mut self, token: TimerToken) -> Vec<O> { self.run(I::TimerFired { token }) }
            fn recv(&mut self, m: &Value) -> Vec<O> { let attempt = self.id(); self.run(I::Message { attempt, message: SocketMessage::Text(m.to_string()) }) }
            fn snap(&mut self) -> Vec<O> { self.recv(&json!({"type": "snapshot", "items": []})) }
            fn end(&mut self, end: SocketEnd) -> Vec<O> { let attempt = self.id(); self.run(I::Ended { attempt, end }) }
            fn live(&mut self) -> AttemptId { self.run(I::Start); self.open(); let a = self.id(); assert!(self.snap().iter().any(|o| matches!(o, O::Live { .. }))); a }
        }
    }
    methods! {
        fn sent(o: &[O]) -> Vec<Value> { o.iter().filter_map(|x| lut! { x; O::Send { text, .. } => Some(serde_json::from_str(text).unwrap()); _ => None; }).collect() }
        fn frames(o: &[O]) -> Vec<&UpdatesFrame> { o.iter().filter_map(|x| lut! { x; O::Frame { frame } => Some(frame); _ => None; }).collect() }
        fn state(o: &[O]) -> Option<&CS> { o.iter().rev().find_map(|x| lut! { x; O::StateChanged { state } => Some(state); _ => None; }) }
        fn connects(o: &[O]) -> Vec<AttemptId> { o.iter().filter_map(|x| lut! { x; O::Connect { attempt } => Some(*attempt); _ => None; }).collect() }
        fn timer(o: &[O], k: TimerKind) -> Option<(TimerToken, u64)> { o.iter().find_map(|x| lut! { x; O::ScheduleTimer { token, delay_ms } if token.kind == k => Some((*token, *delay_ms)); _ => None; }) }
        fn reconn(o: &[O]) -> Option<&LE> { lut! { state(o); Some(CS::Reconnecting { reason, .. }) => Some(reason); _ => None; } }
        fn failed(o: &[O]) -> Option<&LE> { lut! { state(o); Some(CS::Failed { error }) => Some(error); _ => None; } }
        fn offline_end() -> SocketEnd { SocketEnd::Failed(ConnectionFailure::Transport(TransportError::Offline { message: "down".into() })) }
        #[test] fn transcript_and_discovery() {
            let transcript = ws_transcript("recorded-updates-ws.jsonl");
            let WsLine::Send(first_watch) = &transcript[0] else { panic!("expected watch"); };
            let ids_of = |v: &Value| -> Vec<String> { v["session_ids"].as_array().unwrap().iter().map(|x| x.as_str().unwrap().to_owned()).collect() };
            let mut h = H::new();
            assert_eq!(h.0.set_watch(ids_of(first_watch)).unwrap().len(), 0);
            eqs! { timer(&h.run(I::Start), TimerKind::Watchdog).unwrap().1 => 70_000; sent(&h.open()) => std::slice::from_ref(first_watch); }
            let mut snaps = 0;
            for line in &transcript[1..] {
                lut! { line;
                    WsLine::Send(w) => { let mut exp = w.clone(); exp["snapshot"] = json!("added"); assert_eq!(sent(&h.0.set_watch(ids_of(w)).unwrap()), [exp]); };
                    WsLine::Recv(m) => { let o = h.recv(m); if m["type"] == "snapshot" { snaps += 1; } else if m["type"] == "heartbeat" { assert_eq!(o.len(), 0); } };
                }
            }
            let mut d = H::new();
            d.live();
            let ch = json!({"type": "changed", "items": [{"id": "conv_a", "permission_level": 4}]});
            let added = json!({"type": "watch", "session_ids": ["conv_a"], "snapshot": "added"});
            let rem = d.recv(&json!({"type": "removed", "ids": ["conv_a"]}));
            eqs! { (snaps, h.0.watch().len()) => (3, 2); sent(&d.recv(&ch)) => [added]; frames(&rem) => [&UpdatesFrame::Removed { ids: vec!["conv_a".into()] }]; d.0.watch().len() => 0; }
        }
        #[test] fn resume_and_watchdog() {
            let mut r = H::new();
            let first = r.live();
            r.1 += 44_999;
            assert_eq!(r.run(I::Resume).len(), 0);
            r.1 += 1;
            let stale = r.run(I::Resume);
            r.open();
            let live2 = r.snap();
            r.1 += 1_000;
            let (tok, _) = timer(&r.end(offline_end()), TimerKind::Reconnect).unwrap();
            let exp = r.run(I::Resume);
            r.run(I::Stop);
            let mut wd = H::new();
            let (wd1, _) = timer(&wd.run(I::Start), TimerKind::Watchdog).unwrap();
            wd.open(); wd.1 += 40_000; wd.snap(); wd.1 += 30_000;
            let (wd2, rem_ms) = timer(&wd.tick(wd1), TimerKind::Watchdog).unwrap();
            let saved = wd.1; wd.1 = 0;
            let (wd3, delay) = timer(&wd.tick(wd2), TimerKind::Watchdog).unwrap();
            wd.1 = saved + 40_000;
            let stalled = wd.tick(wd3);
            asserts! {
                stale.iter().any(|o| matches!(o, O::Close { attempt, .. } if *attempt == first));
                live2.contains(&O::Live { attempt: AttemptId(2), resumed: true });
                exp.contains(&O::CancelTimer { token: tok }) && connects(&exp) == [AttemptId(3)];
            }
            eqs! {
                (connects(&stale), connects(&r.run(I::Resume))) => (vec![AttemptId(2)], vec![AttemptId(4)]);
                (rem_ms, delay, connects(&stalled)) => (40_000, 70_000, vec![AttemptId(2)]);
                reconn(&stalled) => Some(&LE::Stalled { silent_ms: 70_000 });
            }
        }
        #[test] fn watch_limits_and_frames() {
            let mut w = H::new();
            w.0.set_watch(["a"]).unwrap(); w.live();
            let ab = json!({"type": "watch", "session_ids": ["a", "b"], "snapshot": "added"});
            let full: Vec<String> = (1..=500).map(|n| format!("s{n}")).collect();
            let lim = WatchError::LimitExceeded { requested: 501, limit: 500 };
            eqs! { sent(&w.0.set_watch(["a", "b"]).unwrap()) => [ab]; w.0.set_watch(["a/b"]) => Err(WatchError::InvalidSessionId { id: "a/b".into() }); w.0.set_watch(["b", "a", "a"]).unwrap().len() => 0; }
            w.1 += 10_000;
            eqs! { connects(&w.end(offline_end())) => [AttemptId(2)]; sent(&w.open()) => [json!({"type": "watch", "session_ids": ["a", "b"]})]; w.0.set_watch(full.iter().cloned().chain(["s501".into()])) => Err(lim.clone()); }
            w.0.set_watch(full).unwrap();
            let over = w.recv(&json!({"type": "changed", "items": [{"id": "bad id"}, {"id": "new_1"}]}));
            let mut h = H::new();
            let a = h.live();
            let unk = h.recv(&json!({"type": "future_event", "k": 1}));
            let bin = h.run(I::Message { attempt: a, message: SocketMessage::Binary(br#"{"type":"removed","ids":["x"]}"#.to_vec()) });
            asserts! {
                over.contains(&O::DiscoveryNotWatched { ids: vec!["bad id".into()], error: WatchError::InvalidSessionId { id: "bad id".into() } });
                over.contains(&O::DiscoveryNotWatched { ids: vec!["new_1".into()], error: lim });
            }
            eqs! { frames(&h.recv(&json!({"type": "hosts_changed"}))) => [&UpdatesFrame::HostsChanged]; frames(&h.recv(&json!({"type": "projects_changed"}))) => [&UpdatesFrame::ProjectsChanged]; frames(&bin) => [&UpdatesFrame::Removed { ids: vec!["x".into()] }]; }
            chk! { frames(&unk)[..] => [UpdatesFrame::Unknown { .. }]; }
        }
        #[test] fn malformed_stop_and_errors() {
            for_cases! { end in { SocketEnd::HandshakeRejected { status: 401 }; SocketEnd::Closed { code: 1008, reason: "u".into() }; } {
                let mut h = H::new(); h.run(I::Start); let o = h.end(end);
                assert!(failed(&o).is_some() && timer(&o, TimerKind::Reconnect).is_none());
            }}
            let mut retry = H::new(); retry.run(I::Start);
            assert!(timer(&retry.end(SocketEnd::HandshakeRejected { status: 502 }), TimerKind::Reconnect).is_some());
            for_cases! { bad in { SocketMessage::Text("not json".into()); SocketMessage::Text(r#"{"type":"snapshot"}"#.into()); SocketMessage::Text(r#"{"type":"changed","items":[{"status":"idle"}]}"#.into()); SocketMessage::Binary(vec![b'{', 0xFF]); } {
                let mut m = H::new(); let att = m.live(); let o = m.run(I::Message { attempt: att, message: bad });
                chk! { o[0] => O::Close { .. }; reconn(&o) => Some(LE::MalformedFrame { .. }); }
            }}
            let mut stop_h = H::new();
            let (wd, _) = timer(&stop_h.run(I::Start), TimerKind::Watchdog).unwrap(); stop_h.open();
            let mut fail_h = H::new(); fail_h.run(I::Start);
            let out_fail = fail_h.run(I::ConnectFailed { attempt: fail_h.id(), error: TransportError::Offline { message: "d".into() } });
            let (rec, _) = timer(&out_fail, TimerKind::Reconnect).unwrap();
            let reconn_conn = connects(&fail_h.tick(rec)).len();
            fail_h.open();
            let out_send = fail_h.run(I::SendFailed { attempt: fail_h.id(), error: TransportError::Other { message: "c".into() } });
            eqs! { state(&stop_h.run(I::Stop)) => Some(&CS::Stopped); stop_h.tick(wd).len() => 0; reconn_conn => 1; }
            chk! { reconn(&out_send) => Some(LE::SendFailed(_)); failed(&fail_h.open()) => Some(LE::HostContract { .. }); }
        }
    }
}
