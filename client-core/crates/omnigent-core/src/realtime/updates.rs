//! `WS /v1/sessions/updates` codec and connection state machine.

use serde_json::{Map, Value};
use thiserror::Error;

use super::backoff::{JitterSource, Retry, RetryConfig, RetryDecision};
use super::host::{ConnectionFailure, SocketEnd, SocketMessage};
use super::link::{AttemptId, ConnectionState, Ids, LinkError, TimerKind, TimerToken};
use crate::http::TransportError;

/// The server's watch-set cap (`_SESSION_UPDATES_MAX_WATCHED`).
pub const MAX_WATCHED_SESSIONS: usize = 500;

/// WebSocket close code the client sends when it stops or abandons a socket ("going away").
pub const CLIENT_CLOSE_CODE: u16 = 1001;

/// Why a watch set was refused.
#[derive(Debug, Clone, PartialEq, Eq, Error)]
pub enum WatchError {
    /// More distinct ids than the server would watch.
    #[error("watching {requested} sessions exceeds the server limit of {limit}")]
    LimitExceeded {
        /// Distinct ids requested.
        requested: usize,
        /// [`MAX_WATCHED_SESSIONS`].
        limit: usize,
    },
    /// An id that is empty or not `[A-Za-z0-9_-]+`.
    #[error("invalid session id {id:?}")]
    InvalidSessionId {
        /// The offending id.
        id: String,
    },
}

/// Whether `id` is a well-formed session id: non-empty `[A-Za-z0-9_-]`.
#[must_use]
pub fn is_valid_session_id(id: &str) -> bool {
    !id.is_empty()
        && id
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || byte == b'_' || byte == b'-')
}

/// A validated, de-duplicated set of watched session ids, kept in first-seen order.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct WatchSet {
    ids: Vec<String>,
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum WatchSnapshot {
    Full,
    Added,
}

impl WatchSet {
    /// Validates `ids`.
    ///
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

    /// The ids, in first-seen order.
    #[must_use]
    pub fn ids(&self) -> &[String] {
        &self.ids
    }

    /// The number of ids.
    #[must_use]
    pub const fn len(&self) -> usize {
        self.ids.len()
    }

    /// Whether no session is watched.
    #[must_use]
    pub const fn is_empty(&self) -> bool {
        self.ids.is_empty()
    }

    /// Whether `id` is watched.
    #[must_use]
    pub fn contains(&self, id: &str) -> bool {
        self.ids.iter().any(|watched| watched == id)
    }

    /// Whether both sets watch the same sessions, in any order.
    #[must_use]
    pub fn same_sessions(&self, other: &Self) -> bool {
        self.len() == other.len() && self.ids.iter().all(|id| other.contains(id))
    }

    /// A `watch` message requesting a full snapshot on any server.
    #[must_use]
    pub fn to_message(&self) -> String {
        self.message(WatchSnapshot::Full)
    }

    fn message(&self, snapshot: WatchSnapshot) -> String {
        let mut message = Map::new();
        message.insert("type".to_owned(), Value::String("watch".to_owned()));
        message.insert(
            "session_ids".to_owned(),
            Value::Array(self.ids.iter().cloned().map(Value::String).collect()),
        );
        if snapshot == WatchSnapshot::Added {
            message.insert("snapshot".to_owned(), Value::String("added".to_owned()));
        }
        Value::Object(message).to_string()
    }

    fn insert(&mut self, id: &str) -> Result<bool, WatchError> {
        if self.contains(id) {
            return Ok(false);
        }
        if !is_valid_session_id(id) {
            return Err(WatchError::InvalidSessionId { id: id.to_owned() });
        }
        if self.len() >= MAX_WATCHED_SESSIONS {
            return Err(WatchError::LimitExceeded {
                requested: self.len() + 1,
                limit: MAX_WATCHED_SESSIONS,
            });
        }
        self.ids.push(id.to_owned());
        Ok(true)
    }

    fn remove_all(&mut self, ids: &[String]) {
        self.ids.retain(|watched| !ids.contains(watched));
    }
}

/// One session row from a `snapshot` or `changed` frame: a full `SessionListItem` dump with explicit nulls, so a null clears its field.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SessionRow {
    id: String,
    raw: Map<String, Value>,
}

impl SessionRow {
    /// Decodes one row.
    ///
    /// # Errors
    /// Returns a description when the row is not an object with a non-empty string `id`.
    pub fn decode(value: Value) -> Result<Self, String> {
        let Value::Object(raw) = value else {
            return Err("row is not a JSON object".to_owned());
        };
        let id = match raw.get("id") {
            Some(Value::String(id)) if !id.is_empty() => id.clone(),
            Some(other) => return Err(format!("row id is not a non-empty string: {other}")),
            None => return Err("row has no id".to_owned()),
        };
        Ok(Self { id, raw })
    }

    /// The session id.
    #[must_use]
    pub fn id(&self) -> &str {
        &self.id
    }

    /// The row as sent.
    #[must_use]
    pub const fn raw(&self) -> &Map<String, Value> {
        &self.raw
    }

    /// The row as sent, by value.
    #[must_use]
    pub fn into_raw(self) -> Map<String, Value> {
        self.raw
    }
}

/// Why an inbound frame could not be decoded.
#[derive(Debug, Clone, PartialEq, Eq, Error)]
pub enum UpdatesError {
    /// A binary frame that is not UTF-8.
    #[error("binary frame is not UTF-8 (valid up to byte {valid_up_to})")]
    NotUtf8 {
        /// Bytes that were valid before the bad sequence.
        valid_up_to: usize,
    },
    /// Not JSON.
    #[error("frame is not JSON: {message}")]
    NotJson {
        /// The decoder's message.
        message: String,
    },
    /// Not a JSON object with a string `type`.
    #[error("frame is not a JSON object with a string type")]
    MissingType,
    /// A known frame without its payload array.
    #[error("{frame_type} frame has no {field} array")]
    MissingField {
        /// The frame type.
        frame_type: String,
        /// The missing key.
        field: &'static str,
    },
    /// One element of a payload array is invalid.
    #[error("{frame_type} frame element {index} is invalid: {message}")]
    InvalidElement {
        /// The frame type.
        frame_type: String,
        /// The 0-based position in the array.
        index: usize,
        /// What is wrong with it.
        message: String,
    },
}

/// One decoded server frame.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum UpdatesFrame {
    /// The watched rows, sent once per `watch`.
    Snapshot {
        /// The rows.
        rows: Vec<SessionRow>,
    },
    /// Rows that changed, including sessions discovered outside the watch set.
    Changed {
        /// The rows.
        rows: Vec<SessionRow>,
    },
    /// Watched sessions that were deleted or are no longer accessible.
    Removed {
        /// Their ids.
        ids: Vec<String>,
    },
    /// The host inventory changed: refetch `/v1/hosts`.
    HostsChanged,
    /// The project list changed: refetch projects.
    ProjectsChanged,
    /// Keepalive.
    Heartbeat,
    /// A frame type this client does not know.
    Unknown {
        /// Its `type`.
        frame_type: String,
        /// The whole frame.
        raw: Map<String, Value>,
    },
}

impl UpdatesFrame {
    /// Decodes a text frame.
    ///
    /// # Errors
    /// Returns an [`UpdatesError`] when the text is not a JSON object with a string `type`, or when a known frame's payload is malformed.
    pub fn decode(text: &str) -> Result<Self, UpdatesError> {
        let value: Value = serde_json::from_str(text).map_err(|error| UpdatesError::NotJson {
            message: error.to_string(),
        })?;
        let Value::Object(mut raw) = value else {
            return Err(UpdatesError::MissingType);
        };
        let frame_type = match raw.get("type") {
            Some(Value::String(frame_type)) => frame_type.clone(),
            _ => return Err(UpdatesError::MissingType),
        };
        Ok(match frame_type.as_str() {
            "snapshot" => Self::Snapshot {
                rows: decode_rows(&frame_type, raw.remove("items"))?,
            },
            "changed" => Self::Changed {
                rows: decode_rows(&frame_type, raw.remove("items"))?,
            },
            "removed" => Self::Removed {
                ids: decode_ids(&frame_type, raw.remove("ids"))?,
            },
            "hosts_changed" => Self::HostsChanged,
            "projects_changed" => Self::ProjectsChanged,
            "heartbeat" => Self::Heartbeat,
            _ => Self::Unknown { frame_type, raw },
        })
    }

    /// Decodes any data frame.
    ///
    /// # Errors
    /// As for [`Self::decode`], plus [`UpdatesError::NotUtf8`].
    pub fn decode_message(message: &SocketMessage) -> Result<Self, UpdatesError> {
        match message {
            SocketMessage::Text(text) => Self::decode(text),
            SocketMessage::Binary(bytes) => {
                let text = std::str::from_utf8(bytes).map_err(|error| UpdatesError::NotUtf8 {
                    valid_up_to: error.valid_up_to(),
                })?;
                Self::decode(text)
            }
        }
    }
}

fn payload_array(
    frame_type: &str,
    field: &'static str,
    value: Option<Value>,
) -> Result<Vec<Value>, UpdatesError> {
    match value {
        Some(Value::Array(values)) => Ok(values),
        _ => Err(UpdatesError::MissingField {
            frame_type: frame_type.to_owned(),
            field,
        }),
    }
}

fn decode_rows(frame_type: &str, value: Option<Value>) -> Result<Vec<SessionRow>, UpdatesError> {
    payload_array(frame_type, "items", value)?
        .into_iter()
        .enumerate()
        .map(|(index, row)| {
            SessionRow::decode(row).map_err(|message| UpdatesError::InvalidElement {
                frame_type: frame_type.to_owned(),
                index,
                message,
            })
        })
        .collect()
}

fn decode_ids(frame_type: &str, value: Option<Value>) -> Result<Vec<String>, UpdatesError> {
    payload_array(frame_type, "ids", value)?
        .into_iter()
        .enumerate()
        .map(|(index, id)| match id {
            Value::String(id) => Ok(id),
            other => Err(UpdatesError::InvalidElement {
                frame_type: frame_type.to_owned(),
                index,
                message: format!("id is not a string: {other}"),
            }),
        })
        .collect()
}

/// Tunables for [`SessionUpdates`].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct UpdatesConfig {
    /// Reconnect policy.
    pub retry: RetryConfig,
    /// Silence, in ms, after which the socket is presumed dead.
    pub silence_timeout_ms: u64,
    /// Silence, in ms, after which [`UpdatesInput::Resume`] replaces a live socket: it may have died while the device slept.
    pub stale_after_ms: u64,
}

impl Default for UpdatesConfig {
    fn default() -> Self {
        Self {
            retry: RetryConfig::default(),
            silence_timeout_ms: 70_000,
            stale_after_ms: 45_000,
        }
    }
}

/// Inputs to [`SessionUpdates::handle`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum UpdatesInput {
    /// Start (or restart after `Stopped` or `Failed`) with a fresh backoff ramp.
    Start,
    /// The app is back (foreground, wake, network restored): what ended starts as with [`Self::Start`], a pending reconnect is made now, and a live socket silent for [`UpdatesConfig::stale_after_ms`] is replaced.
    Resume,
    /// Stop and close the socket.
    Stop,
    /// [`super::WebSocketTransport::connect`] resolved `Err`.
    ConnectFailed {
        /// The attempt it was connecting.
        attempt: AttemptId,
        /// The host's error.
        error: TransportError,
    },
    /// [`super::MessageSink::opened`].
    Opened {
        /// The attempt the sink belongs to.
        attempt: AttemptId,
    },
    /// [`super::MessageSink::message`].
    Message {
        /// The attempt the sink belongs to.
        attempt: AttemptId,
        /// The frame.
        message: SocketMessage,
    },
    /// [`super::MessageSink::ended`].
    Ended {
        /// The attempt the sink belongs to.
        attempt: AttemptId,
        /// How it ended.
        end: SocketEnd,
    },
    /// [`super::WebSocketHandle::send_text`] for a [`UpdatesOutput::Send`] resolved `Err`.
    SendFailed {
        /// The attempt it was sent on.
        attempt: AttemptId,
        /// The host's error.
        error: TransportError,
    },
    /// A timer scheduled with [`UpdatesOutput::ScheduleTimer`] fired.
    TimerFired {
        /// Its token.
        token: TimerToken,
    },
}

/// Work for the driver, returned in execution order.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum UpdatesOutput {
    /// Build the upgrade request (with fresh credentials) and connect it with a sink for `attempt`.
    Connect {
        /// The new attempt.
        attempt: AttemptId,
    },
    /// Send `text` on the socket for `attempt`.
    Send {
        /// The attempt to send on.
        attempt: AttemptId,
        /// The frame text.
        text: String,
    },
    /// Close the socket for `attempt`, or cancel its handshake if it is still pending.
    Close {
        /// The attempt to close.
        attempt: AttemptId,
        /// The close code.
        code: u16,
        /// The close reason.
        reason: String,
    },
    /// Deliver [`UpdatesInput::TimerFired`] with `token` after `delay_ms`.
    ScheduleTimer {
        /// The token to deliver.
        token: TimerToken,
        /// The delay from the current `now_ms`.
        delay_ms: u64,
    },
    /// The timer `token` is no longer needed.
    CancelTimer {
        /// Its token.
        token: TimerToken,
    },
    /// The public connection state changed.
    StateChanged {
        /// The new state.
        state: ConnectionState,
    },
    /// The first snapshot arrived on `attempt`.
    Live {
        /// The live attempt.
        attempt: AttemptId,
        /// An earlier attempt was live: refetch the session list to recover discovery pushes missed while disconnected.
        resumed: bool,
    },
    /// A server frame.
    Frame {
        /// The frame.
        frame: UpdatesFrame,
    },
    /// Sessions the server pushed could not join the watch set, so later changes to them will not arrive.
    DiscoveryNotWatched {
        /// The sessions.
        ids: Vec<String>,
        /// Why.
        error: WatchError,
    },
}

#[derive(Debug, Clone)]
struct SocketAttempt {
    id: AttemptId,
    opened: bool,
    live_at_ms: Option<u64>,
    last_activity_ms: u64,
    watchdog: Option<TimerToken>,
}

/// Pure state machine for the session-updates socket.
#[derive(Debug, Clone)]
pub struct SessionUpdates<J> {
    config: UpdatesConfig,
    jitter: J,
    ids: Ids,
    retry: Retry,
    state: ConnectionState,
    watch: WatchSet,
    attempt: Option<SocketAttempt>,
    reconnect_timer: Option<TimerToken>,
    ever_live: bool,
}

impl<J: JitterSource> SessionUpdates<J> {
    /// An idle machine with an empty watch set.
    pub fn new(config: UpdatesConfig, jitter: J) -> Self {
        Self {
            config,
            jitter,
            ids: Ids::default(),
            retry: Retry::new(config.retry),
            state: ConnectionState::Idle,
            watch: WatchSet::default(),
            attempt: None,
            reconnect_timer: None,
            ever_live: false,
        }
    }

    /// The current public state.
    pub const fn state(&self) -> &ConnectionState {
        &self.state
    }

    /// The current watch set, including discovered sessions.
    pub const fn watch(&self) -> &WatchSet {
        &self.watch
    }

    /// The attempt in flight, if any.
    pub fn current_attempt(&self) -> Option<AttemptId> {
        self.attempt.as_ref().map(|attempt| attempt.id)
    }

    /// Replaces the watch set.
    ///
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

    /// Applies one input at `now_ms` and returns the work it causes, in order.
    pub fn handle(&mut self, now_ms: u64, input: UpdatesInput) -> Vec<UpdatesOutput> {
        let mut out = Vec::new();
        match input {
            UpdatesInput::Start => self.start(now_ms, &mut out),
            UpdatesInput::Resume => self.resume(now_ms, &mut out),
            UpdatesInput::Stop => self.stop(&mut out),
            UpdatesInput::ConnectFailed { attempt, error } => {
                if self.is_current(attempt) {
                    let error = LinkError::Connection(ConnectionFailure::Transport(error));
                    self.lose(now_ms, error, false, &mut out);
                }
            }
            UpdatesInput::Opened { attempt } => {
                if self.is_current(attempt) {
                    self.on_opened(now_ms, &mut out);
                }
            }
            UpdatesInput::Message { attempt, message } => {
                if self.is_current(attempt) {
                    self.on_message(now_ms, &message, &mut out);
                }
            }
            UpdatesInput::Ended { attempt, end } => {
                if self.is_current(attempt) {
                    let error = match end {
                        SocketEnd::Closed { code, reason } => {
                            LinkError::SocketClosed { code, reason }
                        }
                        SocketEnd::HandshakeRejected { status } => LinkError::HttpStatus { status },
                        SocketEnd::Failed(failure) => LinkError::Connection(failure),
                    };
                    self.lose(now_ms, error, false, &mut out);
                }
            }
            UpdatesInput::SendFailed { attempt, error } => {
                if self.is_current(attempt) {
                    self.lose(now_ms, LinkError::SendFailed(error), true, &mut out);
                }
            }
            UpdatesInput::TimerFired { token } => self.on_timer(now_ms, token, &mut out),
        }
        out
    }

    fn is_current(&self, attempt: AttemptId) -> bool {
        self.current_attempt() == Some(attempt)
    }

    fn start(&mut self, now_ms: u64, out: &mut Vec<UpdatesOutput>) {
        match self.state {
            ConnectionState::Connecting
            | ConnectionState::Live
            | ConnectionState::Reconnecting { .. } => {}
            ConnectionState::Idle
            | ConnectionState::Closed
            | ConnectionState::Stopped
            | ConnectionState::Failed { .. } => {
                self.retry.reset();
                self.set_state(ConnectionState::Connecting, out);
                self.connect(now_ms, out);
            }
        }
    }

    fn resume(&mut self, now_ms: u64, out: &mut Vec<UpdatesOutput>) {
        if let Some(token) = self.reconnect_timer.take() {
            out.push(UpdatesOutput::CancelTimer { token });
            self.connect(now_ms, out);
            return;
        }
        let stale_silence = self
            .attempt
            .as_ref()
            .filter(|attempt| attempt.live_at_ms.is_some())
            .map(|attempt| now_ms.saturating_sub(attempt.last_activity_ms))
            .filter(|silent_ms| *silent_ms >= self.config.stale_after_ms);
        if let Some(silent_ms) = stale_silence {
            self.lose(now_ms, LinkError::Stalled { silent_ms }, true, out);
            return;
        }
        self.start(now_ms, out);
    }

    fn stop(&mut self, out: &mut Vec<UpdatesOutput>) {
        self.end_attempt(Some("client stopped"), out);
        if let Some(token) = self.reconnect_timer.take() {
            out.push(UpdatesOutput::CancelTimer { token });
        }
        self.set_state(ConnectionState::Stopped, out);
    }

    fn on_opened(&mut self, now_ms: u64, out: &mut Vec<UpdatesOutput>) {
        let Some(attempt) = self.attempt.as_mut() else {
            return;
        };
        if attempt.opened {
            let error = LinkError::HostContract {
                message: "opened was reported twice for one socket".to_owned(),
            };
            self.lose(now_ms, error, true, out);
            return;
        }
        attempt.opened = true;
        attempt.last_activity_ms = now_ms;
        self.send_watch(WatchSnapshot::Full, out);
    }

    fn on_message(&mut self, now_ms: u64, message: &SocketMessage, out: &mut Vec<UpdatesOutput>) {
        let Some(attempt) = self.attempt.as_mut() else {
            return;
        };
        if !attempt.opened {
            let error = LinkError::HostContract {
                message: "a message arrived before the socket opened".to_owned(),
            };
            self.lose(now_ms, error, true, out);
            return;
        }
        attempt.last_activity_ms = now_ms;
        let frame = match UpdatesFrame::decode_message(message) {
            Ok(frame) => frame,
            Err(error) => {
                let error = LinkError::MalformedFrame {
                    message: error.to_string(),
                };
                self.lose(now_ms, error, true, out);
                return;
            }
        };
        match frame {
            UpdatesFrame::Heartbeat => {}
            UpdatesFrame::Snapshot { rows } => {
                self.mark_live(now_ms, out);
                let discovered = self.discover(&rows, out);
                out.push(UpdatesOutput::Frame {
                    frame: UpdatesFrame::Snapshot { rows },
                });
                if discovered {
                    self.send_watch(WatchSnapshot::Added, out);
                }
            }
            UpdatesFrame::Changed { rows } => {
                let discovered = self.discover(&rows, out);
                out.push(UpdatesOutput::Frame {
                    frame: UpdatesFrame::Changed { rows },
                });
                if discovered {
                    self.send_watch(WatchSnapshot::Added, out);
                }
            }
            UpdatesFrame::Removed { ids } => {
                self.watch.remove_all(&ids);
                out.push(UpdatesOutput::Frame {
                    frame: UpdatesFrame::Removed { ids },
                });
            }
            frame @ (UpdatesFrame::HostsChanged
            | UpdatesFrame::ProjectsChanged
            | UpdatesFrame::Unknown { .. }) => out.push(UpdatesOutput::Frame { frame }),
        }
    }

    fn discover(&mut self, rows: &[SessionRow], out: &mut Vec<UpdatesOutput>) -> bool {
        let mut added = false;
        let mut over_limit = Vec::new();
        for row in rows {
            match self.watch.insert(row.id()) {
                Ok(new) => added |= new,
                Err(WatchError::LimitExceeded { .. }) => over_limit.push(row.id().to_owned()),
                Err(error) => out.push(UpdatesOutput::DiscoveryNotWatched {
                    ids: vec![row.id().to_owned()],
                    error,
                }),
            }
        }
        if !over_limit.is_empty() {
            let requested = self.watch.len() + over_limit.len();
            out.push(UpdatesOutput::DiscoveryNotWatched {
                ids: over_limit,
                error: WatchError::LimitExceeded {
                    requested,
                    limit: MAX_WATCHED_SESSIONS,
                },
            });
        }
        added
    }

    fn on_timer(&mut self, now_ms: u64, token: TimerToken, out: &mut Vec<UpdatesOutput>) {
        if self.reconnect_timer == Some(token) {
            self.reconnect_timer = None;
            self.connect(now_ms, out);
            return;
        }
        let Some(attempt) = self.attempt.as_mut() else {
            return;
        };
        if attempt.watchdog != Some(token) {
            return;
        }
        attempt.watchdog = None;
        let silent_ms = now_ms.saturating_sub(attempt.last_activity_ms);
        if silent_ms >= self.config.silence_timeout_ms {
            self.lose(now_ms, LinkError::Stalled { silent_ms }, true, out);
        } else {
            let token = self.ids.timer(TimerKind::Watchdog);
            attempt.watchdog = Some(token);
            out.push(UpdatesOutput::ScheduleTimer {
                token,
                delay_ms: self.config.silence_timeout_ms - silent_ms,
            });
        }
    }

    fn mark_live(&mut self, now_ms: u64, out: &mut Vec<UpdatesOutput>) {
        let Some(attempt) = self.attempt.as_mut() else {
            return;
        };
        if attempt.live_at_ms.is_some() {
            return;
        }
        attempt.live_at_ms = Some(now_ms);
        let id = attempt.id;
        self.retry.on_live();
        self.set_state(ConnectionState::Live, out);
        out.push(UpdatesOutput::Live {
            attempt: id,
            resumed: self.ever_live,
        });
        self.ever_live = true;
    }

    fn send_watch(&self, snapshot: WatchSnapshot, out: &mut Vec<UpdatesOutput>) {
        if let Some(attempt) = self.attempt.as_ref().filter(|attempt| attempt.opened) {
            out.push(UpdatesOutput::Send {
                attempt: attempt.id,
                text: self.watch.message(snapshot),
            });
        }
    }

    fn connect(&mut self, now_ms: u64, out: &mut Vec<UpdatesOutput>) {
        let id = self.ids.attempt();
        let watchdog = self.ids.timer(TimerKind::Watchdog);
        self.attempt = Some(SocketAttempt {
            id,
            opened: false,
            live_at_ms: None,
            last_activity_ms: now_ms,
            watchdog: Some(watchdog),
        });
        out.push(UpdatesOutput::Connect { attempt: id });
        out.push(UpdatesOutput::ScheduleTimer {
            token: watchdog,
            delay_ms: self.config.silence_timeout_ms,
        });
    }

    fn end_attempt(
        &mut self,
        close_reason: Option<&str>,
        out: &mut Vec<UpdatesOutput>,
    ) -> Option<u64> {
        let attempt = self.attempt.take()?;
        if let Some(reason) = close_reason {
            out.push(UpdatesOutput::Close {
                attempt: attempt.id,
                code: CLIENT_CLOSE_CODE,
                reason: reason.to_owned(),
            });
        }
        if let Some(token) = attempt.watchdog {
            out.push(UpdatesOutput::CancelTimer { token });
        }
        attempt.live_at_ms
    }

    fn lose(&mut self, now_ms: u64, error: LinkError, close: bool, out: &mut Vec<UpdatesOutput>) {
        if self.attempt.is_none() {
            return;
        }
        let live_for_ms = self
            .end_attempt(close.then_some("client reconnecting"), out)
            .map(|live_at| now_ms.saturating_sub(live_at));
        match self.retry.after_loss(&error, live_for_ms, &mut self.jitter) {
            RetryDecision::GiveUp => self.set_state(ConnectionState::Failed { error }, out),
            RetryDecision::Reconnect { delay_ms, failures } => {
                self.set_state(
                    ConnectionState::Reconnecting {
                        reason: error,
                        failures,
                        delay_ms,
                    },
                    out,
                );
                if delay_ms == 0 {
                    self.connect(now_ms, out);
                } else {
                    let token = self.ids.timer(TimerKind::Reconnect);
                    self.reconnect_timer = Some(token);
                    out.push(UpdatesOutput::ScheduleTimer { token, delay_ms });
                }
            }
        }
    }

    fn set_state(&mut self, state: ConnectionState, out: &mut Vec<UpdatesOutput>) {
        if self.state != state {
            self.state = state.clone();
            out.push(UpdatesOutput::StateChanged { state });
        }
    }
}

#[cfg(test)]
mod tests {
    use serde_json::json;

    use super::*;
    use super::{ConnectionState as CS, LinkError as LE, UpdatesInput as I, UpdatesOutput as O};
    use crate::realtime::test_support::{FixedJitter, WsLine, ws_transcript};

    struct H(SessionUpdates<FixedJitter>, u64);
    impl H {
        fn new() -> Self {
            Self(
                SessionUpdates::new(UpdatesConfig::default(), FixedJitter(0)),
                1_000,
            )
        }
        fn run(&mut self, i: I) -> Vec<O> {
            self.0.handle(self.1, i)
        }
        fn id(&self) -> AttemptId {
            self.0.current_attempt().expect("attempt")
        }
        fn open(&mut self) -> Vec<O> {
            let attempt = self.id();
            self.run(I::Opened { attempt })
        }
        fn tick(&mut self, token: TimerToken) -> Vec<O> {
            self.run(I::TimerFired { token })
        }
        fn recv(&mut self, m: &Value) -> Vec<O> {
            let attempt = self.id();
            self.run(I::Message {
                attempt,
                message: SocketMessage::Text(m.to_string()),
            })
        }
        fn snap(&mut self) -> Vec<O> {
            self.recv(&json!({"type": "snapshot", "items": []}))
        }
        fn end(&mut self, end: SocketEnd) -> Vec<O> {
            let attempt = self.id();
            self.run(I::Ended { attempt, end })
        }
        fn live(&mut self) -> AttemptId {
            self.run(I::Start);
            self.open();
            let a = self.id();
            assert!(self.snap().iter().any(|o| matches!(o, O::Live { .. })));
            a
        }
    }

    fn sent(o: &[O]) -> Vec<Value> {
        o.iter()
            .filter_map(|x| match x {
                O::Send { text, .. } => Some(serde_json::from_str(text).unwrap()),
                _ => None,
            })
            .collect()
    }
    fn frames(o: &[O]) -> Vec<&UpdatesFrame> {
        o.iter()
            .filter_map(|x| match x {
                O::Frame { frame } => Some(frame),
                _ => None,
            })
            .collect()
    }
    fn state(o: &[O]) -> Option<&CS> {
        o.iter().rev().find_map(|x| match x {
            O::StateChanged { state } => Some(state),
            _ => None,
        })
    }
    fn connects(o: &[O]) -> Vec<AttemptId> {
        o.iter()
            .filter_map(|x| match x {
                O::Connect { attempt } => Some(*attempt),
                _ => None,
            })
            .collect()
    }
    fn timer(o: &[O], k: TimerKind) -> Option<(TimerToken, u64)> {
        o.iter().find_map(|x| match x {
            O::ScheduleTimer { token, delay_ms } if token.kind == k => Some((*token, *delay_ms)),
            _ => None,
        })
    }
    fn reconn(o: &[O]) -> Option<&LE> {
        match state(o) {
            Some(CS::Reconnecting { reason, .. }) => Some(reason),
            _ => None,
        }
    }
    fn failed(o: &[O]) -> Option<&LE> {
        match state(o) {
            Some(CS::Failed { error }) => Some(error),
            _ => None,
        }
    }
    fn offline_end() -> SocketEnd {
        SocketEnd::Failed(ConnectionFailure::Transport(TransportError::Offline {
            message: "down".into(),
        }))
    }

    #[test]
    fn transcript_and_discovery() {
        let transcript = ws_transcript("recorded-updates-ws.jsonl");
        let WsLine::Send(first_watch) = &transcript[0] else {
            panic!("expected watch");
        };
        let ids_of = |v: &Value| -> Vec<String> {
            v["session_ids"]
                .as_array()
                .unwrap()
                .iter()
                .map(|x| x.as_str().unwrap().to_owned())
                .collect()
        };
        let mut h = H::new();
        assert_eq!(h.0.set_watch(ids_of(first_watch)).unwrap().len(), 0);
        assert_eq!(
            timer(&h.run(I::Start), TimerKind::Watchdog).unwrap().1,
            70_000
        );
        assert_eq!(sent(&h.open()), std::slice::from_ref(first_watch));
        let mut snaps = 0;
        for line in &transcript[1..] {
            match line {
                WsLine::Send(w) => {
                    let mut exp = w.clone();
                    exp["snapshot"] = json!("added");
                    assert_eq!(sent(&h.0.set_watch(ids_of(w)).unwrap()), [exp]);
                }
                WsLine::Recv(m) => {
                    let o = h.recv(m);
                    if m["type"] == "snapshot" {
                        snaps += 1;
                    } else if m["type"] == "heartbeat" {
                        assert_eq!(o.len(), 0);
                    }
                }
            }
        }
        assert_eq!((snaps, h.0.watch().len()), (3, 2));

        let mut d = H::new();
        d.live();
        let ch = json!({"type": "changed", "items": [{"id": "conv_a", "permission_level": 4}]});
        let added = json!({"type": "watch", "session_ids": ["conv_a"], "snapshot": "added"});
        assert_eq!(sent(&d.recv(&ch)), [added]);
        let rem = d.recv(&json!({"type": "removed", "ids": ["conv_a"]}));
        assert_eq!(
            frames(&rem),
            [&UpdatesFrame::Removed {
                ids: vec!["conv_a".into()]
            }]
        );
        assert_eq!(d.0.watch().len(), 0);
    }

    #[test]
    fn resume_and_watchdog() {
        let mut r = H::new();
        let first = r.live();
        r.1 += 44_999;
        assert_eq!(r.run(I::Resume).len(), 0);
        r.1 += 1;
        let stale = r.run(I::Resume);
        assert!(
            stale
                .iter()
                .any(|o| matches!(o, O::Close { attempt, .. } if *attempt == first))
        );
        assert_eq!(connects(&stale), [AttemptId(2)]);
        r.open();
        assert!(r.snap().contains(&O::Live {
            attempt: AttemptId(2),
            resumed: true
        }));
        r.1 += 1_000;
        let (tok, _) = timer(&r.end(offline_end()), TimerKind::Reconnect).unwrap();
        let exp = r.run(I::Resume);
        assert!(exp.contains(&O::CancelTimer { token: tok }) && connects(&exp) == [AttemptId(3)]);
        r.run(I::Stop);
        assert_eq!(connects(&r.run(I::Resume)), [AttemptId(4)]);

        let mut wd = H::new();
        let (wd1, _) = timer(&wd.run(I::Start), TimerKind::Watchdog).unwrap();
        wd.open();
        wd.1 += 40_000;
        wd.snap();
        wd.1 += 30_000;
        let (wd2, rem) = timer(&wd.tick(wd1), TimerKind::Watchdog).unwrap();
        let saved = wd.1;
        wd.1 = 0;
        let (wd3, delay) = timer(&wd.tick(wd2), TimerKind::Watchdog).unwrap();
        wd.1 = saved + 40_000;
        let stalled = wd.tick(wd3);
        assert_eq!(
            (rem, delay, connects(&stalled)),
            (40_000, 70_000, vec![AttemptId(2)])
        );
        assert_eq!(reconn(&stalled), Some(&LE::Stalled { silent_ms: 70_000 }));
    }

    #[test]
    fn watch_limits_and_ends() {
        let mut w = H::new();
        w.0.set_watch(["a"]).unwrap();
        w.live();
        let ab = json!({"type": "watch", "session_ids": ["a", "b"], "snapshot": "added"});
        assert_eq!(sent(&w.0.set_watch(["a", "b"]).unwrap()), [ab]);
        assert_eq!(w.0.set_watch(["b", "a", "a"]).unwrap().len(), 0);
        assert_eq!(
            w.0.set_watch(["a/b"]),
            Err(WatchError::InvalidSessionId { id: "a/b".into() })
        );
        w.1 += 10_000;
        assert_eq!(connects(&w.end(offline_end())), [AttemptId(2)]);
        assert_eq!(
            sent(&w.open()),
            [json!({"type": "watch", "session_ids": ["a", "b"]})]
        );
        let full: Vec<String> = (1..=500).map(|n| format!("s{n}")).collect();
        let lim = WatchError::LimitExceeded {
            requested: 501,
            limit: 500,
        };
        assert_eq!(
            w.0.set_watch(full.iter().cloned().chain(["s501".into()])),
            Err(lim.clone())
        );
        w.0.set_watch(full).unwrap();
        let over =
            w.recv(&json!({"type": "changed", "items": [{"id": "bad id"}, {"id": "new_1"}]}));
        let bad_err = WatchError::InvalidSessionId {
            id: "bad id".into(),
        };
        assert!(over.contains(&O::DiscoveryNotWatched {
            ids: vec!["bad id".into()],
            error: bad_err
        }));
        assert!(over.contains(&O::DiscoveryNotWatched {
            ids: vec!["new_1".into()],
            error: lim
        }));

        for end in [
            SocketEnd::HandshakeRejected { status: 401 },
            SocketEnd::Closed {
                code: 1008,
                reason: "u".into(),
            },
        ] {
            let mut h = H::new();
            h.run(I::Start);
            let o = h.end(end);
            assert!(failed(&o).is_some() && timer(&o, TimerKind::Reconnect).is_none());
        }
        let mut retry = H::new();
        retry.run(I::Start);
        let o = retry.end(SocketEnd::HandshakeRejected { status: 502 });
        assert!(timer(&o, TimerKind::Reconnect).is_some());
    }

    #[test]
    fn frames_malformed_stop_and_errors() {
        let mut h = H::new();
        let a = h.live();
        assert_eq!(
            frames(&h.recv(&json!({"type": "hosts_changed"}))),
            [&UpdatesFrame::HostsChanged]
        );
        assert_eq!(
            frames(&h.recv(&json!({"type": "projects_changed"}))),
            [&UpdatesFrame::ProjectsChanged]
        );
        let unk = h.recv(&json!({"type": "future_event", "k": 1}));
        assert!(matches!(frames(&unk)[..], [UpdatesFrame::Unknown { .. }]));
        let bin = SocketMessage::Binary(br#"{"type":"removed","ids":["x"]}"#.to_vec());
        let out = h.run(I::Message {
            attempt: a,
            message: bin,
        });
        assert_eq!(
            frames(&out),
            [&UpdatesFrame::Removed {
                ids: vec!["x".into()]
            }]
        );

        for bad in [
            SocketMessage::Text("not json".into()),
            SocketMessage::Text(r#"{"type":"snapshot"}"#.into()),
            SocketMessage::Text(r#"{"type":"changed","items":[{"status":"idle"}]}"#.into()),
            SocketMessage::Binary(vec![b'{', 0xFF]),
        ] {
            let mut m = H::new();
            let att = m.live();
            let o = m.run(I::Message {
                attempt: att,
                message: bad,
            });
            assert!(matches!(o[0], O::Close { .. }));
            assert!(matches!(reconn(&o), Some(LE::MalformedFrame { .. })));
        }

        let mut stop_h = H::new();
        let (wd, _) = timer(&stop_h.run(I::Start), TimerKind::Watchdog).unwrap();
        stop_h.open();
        assert_eq!(state(&stop_h.run(I::Stop)), Some(&CS::Stopped));
        assert_eq!(stop_h.tick(wd).len(), 0);

        let mut fail_h = H::new();
        fail_h.run(I::Start);
        let err = TransportError::Offline {
            message: "d".into(),
        };
        let out_fail = fail_h.run(I::ConnectFailed {
            attempt: fail_h.id(),
            error: err,
        });
        let (rec, _) = timer(&out_fail, TimerKind::Reconnect).unwrap();
        assert_eq!(connects(&fail_h.tick(rec)).len(), 1);
        fail_h.open();
        let err = TransportError::Other {
            message: "c".into(),
        };
        let out_send = fail_h.run(I::SendFailed {
            attempt: fail_h.id(),
            error: err,
        });
        assert!(matches!(reconn(&out_send), Some(LE::SendFailed(_))));
        assert!(matches!(
            failed(&fail_h.open()),
            Some(LE::HostContract { .. })
        ));
    }
}
