//! `WS /v1/sessions/updates` codec and connection state machine.
//!
//! The wire protocol (`docs/wire-contract.md` §4):
//!
//! - Client → server: `{"type":"watch","session_ids":[...]}`. Each message replaces the
//!   previous watch set. The server caps the set at 500 and silently drops the excess, so the
//!   client refuses to build a larger set ([`WatchError::LimitExceeded`]) instead of losing
//!   sessions without notice. An open socket can request only the newly added rows with
//!   `"snapshot":"added"`; servers that ignore it still return a usable full snapshot.
//! - Server → client: `snapshot` (once per `watch`), `changed`, `removed`, `hosts_changed`,
//!   `projects_changed` and `heartbeat` (after 30 s without traffic). Any other `type` decodes
//!   to [`UpdatesFrame::Unknown`] and is forwarded, never dropped. Unknown keys such as trace
//!   context are ignored.
//!
//! [`SessionUpdates`] handles connecting, re-sending the watch set on every open, discovery
//! (a `changed` row for an unwatched session joins the watch set, as in `NativeLab`), and
//! the 70 s silence watchdog (two missed heartbeats). Reconnects use the shared backoff. After
//! a reconnect, [`UpdatesOutput::Live`] carries `resumed: true`. The caller must then refetch
//! the session list, because discovery pushes sent while disconnected are not replayed.
//! [`UpdatesInput::Resume`], sent when the app comes back, makes a pending reconnect now and
//! replaces a live socket silent for [`UpdatesConfig::stale_after_ms`] (45 s).
//!
//! Session rows are kept as JSON behind [`SessionRow`] until WP1's typed
//! `omnigent_protocol::sessions` list item lands. Only [`SessionRow::decode`] changes then.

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

/// Whether `id` is a well-formed session id: non-empty `[A-Za-z0-9_-]`. This is `NativeLab`'s
/// `validateIdentifier`.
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
    /// Validates `ids`. Duplicates collapse to their first occurrence.
    ///
    /// # Errors
    ///
    /// [`WatchError::LimitExceeded`] when more than [`MAX_WATCHED_SESSIONS`] distinct ids
    /// remain. It is checked before the ids themselves. Otherwise
    /// [`WatchError::InvalidSessionId`] for the first malformed id.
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

    /// Adds `id`. Returns whether it was new.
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

/// One session row from a `snapshot` or `changed` frame: a full `SessionListItem` dump with
/// explicit nulls, so a null clears its field.
///
/// This is the seam for WP1's typed rows. Today it keeps the raw JSON object and checks only
/// the `id`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SessionRow {
    id: String,
    raw: Map<String, Value>,
}

impl SessionRow {
    /// Decodes one row.
    ///
    /// # Errors
    ///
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
    ///
    /// Returns an [`UpdatesError`] when the text is not a JSON object with a string `type`, or
    /// when a known frame's payload is malformed.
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

    /// Decodes any data frame. Binary frames must hold UTF-8 JSON, as `NativeLab` accepts.
    ///
    /// # Errors
    ///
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
    /// Silence, in ms, after which the socket is presumed dead. The default is 70 s
    /// (`HEARTBEAT_WATCHDOG_MS` in `web/src/lib/sessionUpdatesSocket.ts`, a little over two
    /// 30 s heartbeats).
    pub silence_timeout_ms: u64,
    /// Silence, in ms, after which [`UpdatesInput::Resume`] replaces a live socket: it may have
    /// died while the device slept. The default is 45 s, half again the 30 s heartbeat.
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

/// Inputs to [`SessionUpdates::handle`]. The watch set changes through
/// [`SessionUpdates::set_watch`], which can fail.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum UpdatesInput {
    /// Start (or restart after `Stopped` or `Failed`) with a fresh backoff ramp. This does
    /// nothing while already running.
    Start,
    /// The app is back (foreground, wake, network restored): what ended starts as with
    /// [`Self::Start`], a pending reconnect is made now, and a live socket silent for
    /// [`UpdatesConfig::stale_after_ms`] is replaced. An attempt in flight is left alone.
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
    /// Build the upgrade request (with fresh credentials) and connect it with a sink for
    /// `attempt`.
    Connect {
        /// The new attempt.
        attempt: AttemptId,
    },
    /// Send `text` on the socket for `attempt`. Report a failure with
    /// [`UpdatesInput::SendFailed`].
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
        /// An earlier attempt was live: refetch the session list to recover discovery pushes
        /// missed while disconnected.
        resumed: bool,
    },
    /// A server frame. Heartbeats are not forwarded.
    Frame {
        /// The frame.
        frame: UpdatesFrame,
    },
    /// Sessions the server pushed could not join the watch set, so later changes to them will
    /// not arrive. Refetch the list, or narrow the watch set, to keep them visible.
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

/// Pure state machine for the session-updates socket. See the [module docs](self).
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

    /// Replaces the watch set. If the socket is open and the sessions changed, the result holds
    /// the `watch` message to send. Otherwise it is sent on the next open.
    ///
    /// # Errors
    ///
    /// See [`WatchSet::new`]. On error nothing is sent and the current set is kept.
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

    /// Applies one input at `now_ms` and returns the work it causes, in order. Inputs for a
    /// stale attempt or timer return nothing.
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

    /// Adds pushed rows for unwatched sessions to the watch set. Returns whether any joined.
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

    /// Drops the current attempt, closing the socket with `close_reason` if given. Returns when
    /// it went live, if it did.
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
    use crate::realtime::test_support::{FixedJitter, WsLine, ws_transcript};

    struct Harness {
        machine: SessionUpdates<FixedJitter>,
        now: u64,
    }

    impl Harness {
        fn new() -> Self {
            Self {
                machine: SessionUpdates::new(UpdatesConfig::default(), FixedJitter(0)),
                now: 1_000,
            }
        }

        fn run(&mut self, input: UpdatesInput) -> Vec<UpdatesOutput> {
            self.machine.handle(self.now, input)
        }

        fn attempt(&self) -> AttemptId {
            self.machine
                .current_attempt()
                .expect("an attempt in flight")
        }

        fn open(&mut self) -> Vec<UpdatesOutput> {
            let attempt = self.attempt();
            self.run(UpdatesInput::Opened { attempt })
        }

        fn recv(&mut self, message: &Value) -> Vec<UpdatesOutput> {
            let attempt = self.attempt();
            self.run(UpdatesInput::Message {
                attempt,
                message: SocketMessage::Text(message.to_string()),
            })
        }

        fn end(&mut self, end: SocketEnd) -> Vec<UpdatesOutput> {
            let attempt = self.attempt();
            self.run(UpdatesInput::Ended { attempt, end })
        }

        fn live(&mut self) -> AttemptId {
            self.run(UpdatesInput::Start);
            self.open();
            let attempt = self.attempt();
            let outputs = self.recv(&json!({"type": "snapshot", "items": []}));
            assert!(
                outputs
                    .iter()
                    .any(|o| matches!(o, UpdatesOutput::Live { .. }))
            );
            attempt
        }
    }

    fn sent(outputs: &[UpdatesOutput]) -> Vec<Value> {
        outputs
            .iter()
            .filter_map(|o| match o {
                UpdatesOutput::Send { text, .. } => Some(serde_json::from_str(text).unwrap()),
                _ => None,
            })
            .collect()
    }

    fn frames(outputs: &[UpdatesOutput]) -> Vec<&UpdatesFrame> {
        outputs
            .iter()
            .filter_map(|o| match o {
                UpdatesOutput::Frame { frame } => Some(frame),
                _ => None,
            })
            .collect()
    }

    fn last_state(outputs: &[UpdatesOutput]) -> Option<&ConnectionState> {
        outputs.iter().rev().find_map(|o| match o {
            UpdatesOutput::StateChanged { state } => Some(state),
            _ => None,
        })
    }

    fn connects(outputs: &[UpdatesOutput]) -> Vec<AttemptId> {
        outputs
            .iter()
            .filter_map(|o| match o {
                UpdatesOutput::Connect { attempt } => Some(*attempt),
                _ => None,
            })
            .collect()
    }

    fn timer(outputs: &[UpdatesOutput], kind: TimerKind) -> Option<(TimerToken, u64)> {
        outputs.iter().find_map(|o| match o {
            UpdatesOutput::ScheduleTimer { token, delay_ms } if token.kind == kind => {
                Some((*token, *delay_ms))
            }
            _ => None,
        })
    }

    fn ids_of(message: &Value) -> Vec<String> {
        message["session_ids"]
            .as_array()
            .unwrap()
            .iter()
            .map(|id| id.as_str().unwrap().to_owned())
            .collect()
    }

    fn offline_end() -> SocketEnd {
        SocketEnd::Failed(ConnectionFailure::Transport(TransportError::Offline {
            message: "Could not connect to the server.".into(),
        }))
    }

    #[test]
    fn recorded_transcript_and_discovery_update_watch_set() {
        let transcript = ws_transcript("recorded-updates-ws.jsonl");
        let WsLine::Send(first_watch) = &transcript[0] else {
            panic!("the transcript starts with a watch");
        };
        let mut harness = Harness::new();
        assert_eq!(harness.machine.set_watch(ids_of(first_watch)).unwrap(), []);
        let start = harness.run(UpdatesInput::Start);
        assert_eq!(
            timer(&start, TimerKind::Watchdog).map(|(_, d)| d),
            Some(70_000)
        );
        assert_eq!(sent(&harness.open()), std::slice::from_ref(first_watch));

        let mut snapshots = 0;
        for line in &transcript[1..] {
            match line {
                WsLine::Send(watch) => {
                    let out = harness.machine.set_watch(ids_of(watch)).unwrap();
                    let mut expected = watch.clone();
                    expected["snapshot"] = json!("added");
                    assert_eq!(sent(&out), [expected]);
                }
                WsLine::Recv(message) => {
                    let out = harness.recv(message);
                    if message["type"] == "snapshot" {
                        snapshots += 1;
                    } else if message["type"] == "heartbeat" {
                        assert_eq!(out, []);
                    }
                }
            }
        }
        assert_eq!(snapshots, 3);
        assert_eq!(harness.machine.watch().len(), 2);

        // Unwatched row pushed in `changed` joins watch set; `removed` drops it.
        let mut discovery = Harness::new();
        discovery.live();
        let added = discovery
            .recv(&json!({"type": "changed", "items": [{"id": "conv_a", "permission_level": 4}]}));
        assert_eq!(
            sent(&added),
            [json!({"type": "watch", "session_ids": ["conv_a"], "snapshot": "added"})]
        );
        let removed = discovery.recv(&json!({"type": "removed", "ids": ["conv_a"]}));
        assert_eq!(
            frames(&removed),
            [&UpdatesFrame::Removed {
                ids: vec!["conv_a".into()]
            }]
        );
        assert!(discovery.machine.watch().is_empty());
    }

    #[test]
    fn resume_expedites_reconnect_replaces_stale_socket_and_starts_stopped() {
        let mut harness = Harness::new();
        let first = harness.live();
        harness.now += 44_999;
        assert_eq!(harness.run(UpdatesInput::Resume), []);
        harness.now += 1;
        let stale = harness.run(UpdatesInput::Resume);
        assert!(
            stale
                .iter()
                .any(|o| matches!(o, UpdatesOutput::Close { attempt, .. } if *attempt == first))
        );
        assert_eq!(connects(&stale), [AttemptId(2)]);

        harness.open();
        let resumed = harness.recv(&json!({"type": "snapshot", "items": []}));
        assert!(resumed.contains(&UpdatesOutput::Live {
            attempt: AttemptId(2),
            resumed: true
        }));
        harness.now += 1_000;
        let (token, _) = timer(&harness.end(offline_end()), TimerKind::Reconnect).unwrap();
        let expedited = harness.run(UpdatesInput::Resume);
        assert!(expedited.contains(&UpdatesOutput::CancelTimer { token }));
        assert_eq!(connects(&expedited), [AttemptId(3)]);

        harness.run(UpdatesInput::Stop);
        assert_eq!(connects(&harness.run(UpdatesInput::Resume)), [AttemptId(4)]);
    }

    #[test]
    fn watch_set_limits_incremental_diff_reconnect_and_overflow_discovery() {
        let mut harness = Harness::new();
        harness.machine.set_watch(["a"]).unwrap();
        harness.live();
        // Live expansion requests only added rows; unchanged set sends nothing.
        assert_eq!(
            sent(&harness.machine.set_watch(["a", "b"]).unwrap()),
            [json!({"type": "watch", "session_ids": ["a", "b"], "snapshot": "added"})]
        );
        assert_eq!(harness.machine.set_watch(["b", "a", "a"]).unwrap(), []);
        assert_eq!(
            harness.machine.set_watch(["a/b"]),
            Err(WatchError::InvalidSessionId { id: "a/b".into() })
        );

        // Healthy loss reconnects immediately and restates the full watch set.
        harness.now += 10_000;
        let out = harness.end(offline_end());
        assert_eq!(connects(&out), [AttemptId(2)]);
        assert_eq!(
            sent(&harness.open()),
            [json!({"type": "watch", "session_ids": ["a", "b"]})]
        );

        // Cap at 500 enforced on both set_watch and server-pushed discovery.
        let full: Vec<String> = (1..=500).map(|n| format!("s{n}")).collect();
        let mut too_many = full.clone();
        too_many.push("s501".into());
        assert_eq!(
            harness.machine.set_watch(too_many),
            Err(WatchError::LimitExceeded {
                requested: 501,
                limit: 500
            })
        );
        harness.machine.set_watch(full).unwrap();
        let overflow =
            harness.recv(&json!({"type": "changed", "items": [{"id": "bad id"}, {"id": "new_1"}]}));
        assert!(overflow.contains(&UpdatesOutput::DiscoveryNotWatched {
            ids: vec!["bad id".into()],
            error: WatchError::InvalidSessionId {
                id: "bad id".into()
            },
        }));
        assert!(overflow.contains(&UpdatesOutput::DiscoveryNotWatched {
            ids: vec!["new_1".into()],
            error: WatchError::LimitExceeded {
                requested: 501,
                limit: 500
            },
        }));
    }

    #[test]
    fn handshake_auth_tls_and_policy_violation_are_terminal_while_502_and_1012_retry() {
        for end in [
            SocketEnd::HandshakeRejected { status: 302 },
            SocketEnd::HandshakeRejected { status: 401 },
            SocketEnd::HandshakeRejected { status: 403 },
            SocketEnd::Failed(ConnectionFailure::AuthenticationRequired {
                message: "auth".into(),
            }),
            SocketEnd::Failed(ConnectionFailure::Transport(TransportError::Tls {
                message: "tls".into(),
            })),
            SocketEnd::Closed {
                code: 1008,
                reason: "unauthenticated".into(),
            },
        ] {
            let mut harness = Harness::new();
            harness.run(UpdatesInput::Start);
            let out = harness.end(end.clone());
            assert!(
                matches!(last_state(&out), Some(ConnectionState::Failed { .. })),
                "{end:?}"
            );
            assert_eq!(timer(&out, TimerKind::Reconnect), None);
        }
        for end in [
            SocketEnd::HandshakeRejected { status: 502 },
            SocketEnd::Closed {
                code: 1012,
                reason: "restart".into(),
            },
        ] {
            let mut harness = Harness::new();
            harness.run(UpdatesInput::Start);
            assert!(timer(&harness.end(end), TimerKind::Reconnect).is_some());
        }
    }

    #[test]
    fn silence_watchdog_reschedules_handles_clock_jump_and_stalls_at_70s() {
        let mut harness = Harness::new();
        let start = harness.run(UpdatesInput::Start);
        let (first, _) = timer(&start, TimerKind::Watchdog).unwrap();
        harness.open();
        harness.now += 40_000;
        harness.recv(&json!({"type": "snapshot", "items": []}));
        harness.now += 30_000;
        let (second, remaining) = timer(
            &harness.run(UpdatesInput::TimerFired { token: first }),
            TimerKind::Watchdog,
        )
        .unwrap();
        assert_eq!(remaining, 40_000);

        let saved_now = harness.now;
        harness.now = 0;
        let (third, delay) = timer(
            &harness.run(UpdatesInput::TimerFired { token: second }),
            TimerKind::Watchdog,
        )
        .unwrap();
        assert_eq!(delay, UpdatesConfig::default().silence_timeout_ms);
        harness.now = saved_now + 40_000;
        let stalled = harness.run(UpdatesInput::TimerFired { token: third });
        assert_eq!(
            last_state(&stalled),
            Some(&ConnectionState::Reconnecting {
                reason: LinkError::Stalled { silent_ms: 70_000 },
                failures: 0,
                delay_ms: 0,
            })
        );
        assert_eq!(connects(&stalled), [AttemptId(2)]);
    }

    #[test]
    fn frames_decode_inventory_binary_unknown_and_malformed_reconnects() {
        let mut harness = Harness::new();
        let attempt = harness.live();
        assert_eq!(
            frames(&harness.recv(&json!({"type": "hosts_changed"}))),
            [&UpdatesFrame::HostsChanged]
        );
        assert_eq!(
            frames(&harness.recv(&json!({"type": "projects_changed"}))),
            [&UpdatesFrame::ProjectsChanged]
        );
        assert!(matches!(
            frames(&harness.recv(&json!({"type": "future_event", "k": 1})))[..],
            [UpdatesFrame::Unknown { .. }]
        ));
        let bin = harness.run(UpdatesInput::Message {
            attempt,
            message: SocketMessage::Binary(br#"{"type":"removed","ids":["x"]}"#.to_vec()),
        });
        assert_eq!(
            frames(&bin),
            [&UpdatesFrame::Removed {
                ids: vec!["x".into()]
            }]
        );

        for bad in [
            SocketMessage::Text("not json".into()),
            SocketMessage::Text(r#"{"items":[]}"#.into()),
            SocketMessage::Text(r#"{"type":"snapshot"}"#.into()),
            SocketMessage::Text(r#"{"type":"changed","items":[{"status":"idle"}]}"#.into()),
            SocketMessage::Binary(vec![b'{', 0xFF]),
        ] {
            let mut h = Harness::new();
            let a = h.live();
            let out = h.run(UpdatesInput::Message {
                attempt: a,
                message: bad,
            });
            assert!(matches!(out[0], UpdatesOutput::Close { .. }));
            assert!(matches!(
                last_state(&out),
                Some(ConnectionState::Reconnecting {
                    reason: LinkError::MalformedFrame { .. },
                    ..
                })
            ));
        }
    }

    #[test]
    fn stop_connect_send_failures_and_host_contract_violations() {
        let mut harness = Harness::new();
        let start = harness.run(UpdatesInput::Start);
        let (watchdog, _) = timer(&start, TimerKind::Watchdog).unwrap();
        harness.open();
        let stopped = harness.run(UpdatesInput::Stop);
        assert_eq!(last_state(&stopped), Some(&ConnectionState::Stopped));
        assert_eq!(
            harness.run(UpdatesInput::TimerFired { token: watchdog }),
            []
        );

        // ConnectFailed retries; SendFailed closes and reconnects; double Opened is HostContract.
        let mut h = Harness::new();
        h.run(UpdatesInput::Start);
        let attempt = h.attempt();
        let failed = h.run(UpdatesInput::ConnectFailed {
            attempt,
            error: TransportError::Offline {
                message: "down".into(),
            },
        });
        let (reconnect, _) = timer(&failed, TimerKind::Reconnect).unwrap();
        assert_eq!(
            connects(&h.run(UpdatesInput::TimerFired { token: reconnect })).len(),
            1
        );
        h.open();
        let send_err = h.run(UpdatesInput::SendFailed {
            attempt: h.attempt(),
            error: TransportError::Other {
                message: "closed".into(),
            },
        });
        assert!(matches!(
            last_state(&send_err),
            Some(ConnectionState::Reconnecting {
                reason: LinkError::SendFailed(_),
                ..
            })
        ));

        let mut contract = Harness::new();
        contract.run(UpdatesInput::Start);
        contract.open();
        assert!(matches!(
            last_state(&contract.open()),
            Some(ConnectionState::Failed {
                error: LinkError::HostContract { .. }
            })
        ));
    }
}
