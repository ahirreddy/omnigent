//! The attach connection state machine.

use serde_json::{Map, Value};

use super::codec::{ClientFrame, FrameError, GridSize, ServerFrame};
use super::rest::AttachOptions;
use crate::http::TransportError;
use crate::macros::pub_enums;
use crate::realtime::backoff::{BackoffConfig, JitterSource, Retry, RetryConfig, RetryDecision};
use crate::realtime::link::{AttemptId, Ids, LinkError, TimerKind, TimerToken};
use crate::realtime::{ConnectionFailure, SocketEnd, SocketMessage};

/// Close code the client sends when the user detaches.
pub const CLIENT_DETACH_CODE: u16 = 1000;
/// The server's "terminal not found or session ended" close code.
pub const CLOSE_TERMINAL_NOT_FOUND: u16 = 4404;
/// The server's "control client detached, terminal still alive" close code.
pub const CLOSE_TERMINAL_DETACHED: u16 = 4405;
/// The server's "wrong replica for this slice key" close code.
pub const CLOSE_WRONG_REPLICA: u16 = 4400;
/// The server's internal-error close code.
pub const CLOSE_INTERNAL_ERROR: u16 = 4500;
/// Policy violation: unauthenticated or not authorized.
pub const CLOSE_POLICY_VIOLATION: u16 = 1008;

/// Whether `code` is a transport-shaped close worth reconnecting after.
#[must_use]
pub const fn is_transport_close(code: u16) -> bool {
    matches!(code, 1001 | 1005 | 1006 | 1011 | 1012 | 1013 | 1014)
}

/// Tunables for [`TerminalAttach`].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct AttachConfig {
    /// Reconnect policy.
    pub retry: RetryConfig,
    /// Consecutive failed reconnects before the attach gives up.
    pub max_reconnects: u32,
}

pub(crate) const DEFAULT_RETRY: RetryConfig = RetryConfig {
    backoff: BackoffConfig {
        base_ms: 500,
        max_ms: 30_000,
    },
    healthy_after_ms: 30_000,
    max_not_found_retries: 10,
};
pub(crate) const DEFAULT_MAX_RECONNECTS: u32 = 15;

impl Default for AttachConfig {
    fn default() -> Self {
        Self {
            retry: DEFAULT_RETRY,
            max_reconnects: DEFAULT_MAX_RECONNECTS,
        }
    }
}

pub_enums! {
    /// Why the terminal attach closed without an error.
    #[derive(Debug, Clone, PartialEq, Eq)]
    #[cfg_attr(feature = "uniffi", derive(uniffi::Enum), uniffi(name = "TerminalClosedReason"))]
    pub enum ClosedReason {
        TerminalEnded { reason: String => "The server's close reason." } => "4404: the terminal is gone or not running (its process exited, or it was deleted).",
        Detached { reason: String => "The server's close reason." } => "4405: this attach was detached; the terminal still runs and can be reattached.",
        ServerClosed {
            code: u16 => "The close code.",
            reason: String => "The close reason.",
        } => "The server closed the attach on purpose with another code.",
    }
    /// A failure that stops the attach until the caller starts it again.
    #[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
    pub enum AttachFailure {
        #[error("sign in again to attach to this terminal: {detail}")] AuthenticationRequired { detail: String => "What the server or platform said." } => "The credentials were missing or rejected (401, an auth challenge, or 1008 \"authentication required\").",
        #[error("not allowed to attach to this terminal: {detail}")] AccessDenied {
            detail: String => "What the server said.",
            read_only: bool => "Whether the denied attach was already read-only.",
        } => "The caller may not attach this way (403, or 1008 \"not authorized\").",
        #[error("the server could not attach the terminal: {reason}")] ServerError { reason: String => "The close reason." } => "4500: the server's bridge failed.",
        #[error("no server replica could reach this terminal's host")] WrongReplica => "4400 again after redialling without the slice key.",
        #[error("lost the terminal connection after {attempts} reconnect attempts: {last}")] ReconnectBudgetExhausted {
            last: LinkError => "Why the last attempt ended.",
            attempts: u32 => "Attempts made.",
        } => "The reconnect budget ran out.",
        #[error("{0}")] Unrecoverable(LinkError) => "A failure retrying cannot fix: a redirect, TLS, platform cancellation, a run of 404s, or a host contract violation.",
    }
}

impl AttachFailure {
    /// Whether the user must sign in again.
    #[must_use]
    pub const fn requires_sign_in(&self) -> bool {
        matches!(self, Self::AuthenticationRequired { .. })
    }
}

pub_enums! {
    /// The user-visible attach state.
    #[derive(Debug, Clone, PartialEq, Eq)]
    pub enum AttachState {
        Idle => "Never started.",
        Connecting => "The first attempt since [`AttachInput::Start`] is in flight.",
        Attached { read_only: bool => "Whether input is disabled." } => "The socket is open and the terminal is streaming.",
        Reconnecting {
            reason: LinkError => "Why the last attempt ended.",
            failures: u32 => "Consecutive failed attempts, 0 after a healthy attach (which redials at once).",
            delay_ms: u64 => "The wait before the next attempt, in ms.",
        } => "The connection was lost; another attempt is pending or in flight.",
        Closed { reason: ClosedReason => "Why." } => "The server ended the attach deliberately.",
        Stopped => "The caller detached.",
        Failed { error: AttachFailure => "The failure." } => "A failure.",
    }
}

/// Why input was not sent.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
#[cfg_attr(
    feature = "uniffi",
    derive(uniffi::Enum),
    uniffi(name = "TerminalInputDropReason")
)]
pub enum DropReason {
    /// The socket is not open.
    NotAttached,
    /// The attach is read-only.
    ReadOnly,
}

pub_enums! {
    /// Inputs to [`TerminalAttach::handle`].
    #[derive(Debug, Clone, PartialEq, Eq)]
    pub enum AttachInput {
        Start => "Attach, or reattach after `Closed`, `Stopped` or `Failed`, with a fresh reconnect budget.",
        Stop => "Detach and close the socket.",
        Foreground => "The app (or window) became visible.",
        Input { bytes: Vec<u8> => "The bytes." } => "Bytes the user typed, pasted or produced with the mouse, already encoded by the renderer.",
        Resize { size: GridSize => "The new size." } => "The renderer's grid size changed.",
        ConnectFailed {
            attempt: AttemptId => "The attempt.",
            error: TransportError => "The host's error.",
        } => "[`crate::realtime::WebSocketTransport::connect`] resolved `Err`.",
        Opened { attempt: AttemptId => "The attempt." } => "[`crate::realtime::MessageSink::opened`].",
        Message {
            attempt: AttemptId => "The attempt.",
            message: SocketMessage => "The frame.",
        } => "[`crate::realtime::MessageSink::message`].",
        Ended {
            attempt: AttemptId => "The attempt.",
            end: SocketEnd => "How it ended.",
        } => "[`crate::realtime::MessageSink::ended`].",
        SendFailed {
            attempt: AttemptId => "The attempt it was sent on.",
            error: TransportError => "The host's error.",
        } => "Sending an [`AttachOutput::Send`] failed.",
        TimerFired { token: TimerToken => "Its token." } => "A timer scheduled with [`AttachOutput::ScheduleTimer`] fired.",
    }
    /// Work for the driver, in execution order.
    #[derive(Debug, Clone, PartialEq, Eq)]
    pub enum AttachOutput {
        Connect {
            attempt: AttemptId => "The new attempt.",
            options: AttachOptions => "The options for this attempt; the slice key is dropped after a 4400 close.",
        } => "Build the upgrade request with [`super::TerminalEndpoint::attach_request`] and these options (fresh credentials), and connect it with a sink for `attempt`.",
        Send {
            attempt: AttemptId => "The attempt.",
            message: SocketMessage => "The frame.",
        } => "Send `message` (binary input or a text control frame) on `attempt`'s socket.",
        Close {
            attempt: AttemptId => "The attempt.",
            code: u16 => "The close code.",
            reason: String => "The close reason.",
        } => "Close `attempt`'s socket, or cancel its handshake.",
        ScheduleTimer {
            token: TimerToken => "The token.",
            delay_ms: u64 => "The delay from the current `now_ms`.",
        } => "Deliver [`AttachInput::TimerFired`] with `token` after `delay_ms`.",
        CancelTimer { token: TimerToken => "The token." } => "The timer `token` is no longer needed.",
        StateChanged { state: AttachState => "The new state." } => "The public state changed.",
        ResetScreen => "A reattach is starting: clear the renderer's screen before the next output (the server's seed of the current screen).",
        Output { bytes: Vec<u8> => "The bytes." } => "Pane output for the renderer.",
        TmuxReplies { queries: Vec<String> => "Query identifiers." } => "The queries tmux answers itself on this attach.",
        ClipboardWrite { data: Vec<u8> => "UTF-8 bytes." } => "tmux copied a selection: offer it to the local clipboard.",
        UnknownFrame {
            frame_type: String => "Its `type`.",
            raw: Map<String, Value> => "The frame.",
        } => "A control frame this client does not know. Log it.",
        FrameRejected { error: FrameError => "Why." } => "A control frame that could not be decoded. The attach continues; log it.",
        InputDropped {
            len: usize => "How many bytes.",
            reason: DropReason => "Why.",
        } => "Input that was not sent. Show it (for example \"Not connected\" or \"Read-only\").",
    }
}

#[derive(Debug, Clone)]
struct Attempt {
    id: AttemptId,
    opened_at_ms: Option<u64>,
    sent_size: Option<GridSize>,
}

enum Loss {
    Retry(LinkError),
    Fail(AttachFailure),
    Close(ClosedReason),
    Keyless(LinkError),
}

/// Pure state machine for one terminal attach. See the [module docs](self).
#[derive(Debug, Clone)]
pub struct TerminalAttach<J> {
    config: AttachConfig,
    options: AttachOptions,
    keyless: bool,
    jitter: J,
    ids: Ids,
    retry: Retry,
    state: AttachState,
    attempt: Option<Attempt>,
    reconnect_timer: Option<TimerToken>,
    size: Option<GridSize>,
    ever_attached: bool,
}

impl<J: JitterSource> TerminalAttach<J> {
    /// An idle machine for an attach with `options`.
    pub fn new(config: AttachConfig, options: AttachOptions, jitter: J) -> Self {
        Self {
            retry: Retry::new(config.retry),
            config,
            options,
            keyless: false,
            jitter,
            ids: Ids::default(),
            state: AttachState::Idle,
            attempt: None,
            reconnect_timer: None,
            size: None,
            ever_attached: false,
        }
    }

    /// The current state.
    pub const fn state(&self) -> &AttachState {
        &self.state
    }

    /// The attempt in flight, if any.
    pub fn current_attempt(&self) -> Option<AttemptId> {
        self.attempt.as_ref().map(|attempt| attempt.id)
    }

    /// The last grid size the renderer reported.
    pub const fn grid_size(&self) -> Option<GridSize> {
        self.size
    }

    /// Applies one input at `now_ms` and returns the work it causes, in order.
    pub fn handle(&mut self, now_ms: u64, input: AttachInput) -> Vec<AttachOutput> {
        let mut out = Vec::new();
        match input {
            AttachInput::Start => self.start(now_ms, &mut out),
            AttachInput::Stop => self.stop(&mut out),
            AttachInput::Foreground => self.foreground(now_ms, &mut out),
            AttachInput::Input { bytes } => self.input(bytes, &mut out),
            AttachInput::Resize { size } => {
                self.size = Some(size);
                self.send_size(&mut out);
            }
            AttachInput::ConnectFailed { attempt, error } => {
                if self.is_current(attempt) {
                    let loss = connection_loss(ConnectionFailure::Transport(error));
                    self.lose(now_ms, loss, false, &mut out);
                }
            }
            AttachInput::Opened { attempt } => {
                if self.is_current(attempt) {
                    self.opened(now_ms, &mut out);
                }
            }
            AttachInput::Message { attempt, message } => {
                if self.is_current(attempt) {
                    self.message(now_ms, message, &mut out);
                }
            }
            AttachInput::Ended { attempt, end } => {
                if self.is_current(attempt) {
                    let loss = self.classify_end(end);
                    self.lose(now_ms, loss, false, &mut out);
                }
            }
            AttachInput::SendFailed { attempt, error } => {
                if self.is_current(attempt) {
                    let loss = Loss::Retry(LinkError::SendFailed(error));
                    self.lose(now_ms, loss, true, &mut out);
                }
            }
            AttachInput::TimerFired { token } => {
                if self.reconnect_timer == Some(token) {
                    self.reconnect_timer = None;
                    self.connect(&mut out);
                }
            }
        }
        out
    }

    fn is_current(&self, attempt: AttemptId) -> bool {
        self.current_attempt() == Some(attempt)
    }

    const fn is_running(&self) -> bool {
        matches!(
            self.state,
            AttachState::Connecting
                | AttachState::Attached { .. }
                | AttachState::Reconnecting { .. }
        )
    }

    fn start(&mut self, _now_ms: u64, out: &mut Vec<AttachOutput>) {
        if self.is_running() {
            return;
        }
        self.retry.reset();
        self.keyless = false;
        self.set_state(AttachState::Connecting, out);
        self.connect(out);
    }

    fn stop(&mut self, out: &mut Vec<AttachOutput>) {
        self.end_attempt(Some("client detached"), out);
        if let Some(token) = self.reconnect_timer.take() {
            out.push(AttachOutput::CancelTimer { token });
        }
        self.set_state(AttachState::Stopped, out);
    }

    fn foreground(&mut self, now_ms: u64, out: &mut Vec<AttachOutput>) {
        match &self.state {
            AttachState::Reconnecting { .. } => {
                if let Some(token) = self.reconnect_timer.take() {
                    out.push(AttachOutput::CancelTimer { token });
                    self.connect(out);
                }
            }
            AttachState::Failed {
                error: AttachFailure::ReconnectBudgetExhausted { .. },
            } => self.start(now_ms, out),
            _ => {}
        }
    }

    fn input(&self, bytes: Vec<u8>, out: &mut Vec<AttachOutput>) {
        if bytes.is_empty() {
            return;
        }
        let attempt = self
            .attempt
            .as_ref()
            .filter(|attempt| attempt.opened_at_ms.is_some());
        let reason = match (attempt, self.options.read_only) {
            (Some(attempt), false) => {
                out.push(AttachOutput::Send {
                    attempt: attempt.id,
                    message: ClientFrame::Input(bytes).encode(),
                });
                return;
            }
            (Some(_), true) => DropReason::ReadOnly,
            (None, _) => DropReason::NotAttached,
        };
        out.push(AttachOutput::InputDropped {
            len: bytes.len(),
            reason,
        });
    }

    fn send_size(&mut self, out: &mut Vec<AttachOutput>) {
        let Some(size) = self.size else {
            return;
        };
        let Some(attempt) = self
            .attempt
            .as_mut()
            .filter(|attempt| attempt.opened_at_ms.is_some())
        else {
            return;
        };
        if attempt.sent_size == Some(size) {
            return;
        }
        attempt.sent_size = Some(size);
        out.push(AttachOutput::Send {
            attempt: attempt.id,
            message: ClientFrame::Resize(size).encode(),
        });
    }

    fn opened(&mut self, now_ms: u64, out: &mut Vec<AttachOutput>) {
        let Some(attempt) = self.attempt.as_mut() else {
            return;
        };
        if attempt.opened_at_ms.is_some() {
            let loss = Loss::Fail(AttachFailure::Unrecoverable(LinkError::HostContract {
                message: "opened was reported twice for one socket".to_owned(),
            }));
            self.lose(now_ms, loss, true, out);
            return;
        }
        attempt.opened_at_ms = Some(now_ms);
        self.retry.on_live();
        self.set_state(
            AttachState::Attached {
                read_only: self.options.read_only,
            },
            out,
        );
        if self.ever_attached {
            out.push(AttachOutput::ResetScreen);
        }
        self.ever_attached = true;
        self.send_size(out);
    }

    fn message(&mut self, now_ms: u64, message: SocketMessage, out: &mut Vec<AttachOutput>) {
        if self
            .attempt
            .as_ref()
            .is_some_and(|attempt| attempt.opened_at_ms.is_none())
        {
            let loss = Loss::Fail(AttachFailure::Unrecoverable(LinkError::HostContract {
                message: "a message arrived before the socket opened".to_owned(),
            }));
            self.lose(now_ms, loss, true, out);
            return;
        }
        out.push(match ServerFrame::decode(message) {
            Ok(ServerFrame::Output(bytes)) => AttachOutput::Output { bytes },
            Ok(ServerFrame::TmuxReplies { queries }) => AttachOutput::TmuxReplies { queries },
            Ok(ServerFrame::ClipboardWrite { data }) => AttachOutput::ClipboardWrite { data },
            Ok(ServerFrame::Unknown { frame_type, raw }) => {
                AttachOutput::UnknownFrame { frame_type, raw }
            }
            Err(error) => AttachOutput::FrameRejected { error },
        });
    }

    fn classify_end(&self, end: SocketEnd) -> Loss {
        match end {
            SocketEnd::Closed { code, reason } => self.classify_close(code, reason),
            SocketEnd::HandshakeRejected { status } => match status {
                401 => Loss::Fail(AttachFailure::AuthenticationRequired {
                    detail: "the server answered the attach with HTTP 401".to_owned(),
                }),
                403 => Loss::Fail(AttachFailure::AccessDenied {
                    detail: "the server answered the attach with HTTP 403".to_owned(),
                    read_only: self.options.read_only,
                }),
                status => Loss::Retry(LinkError::HttpStatus { status }),
            },
            SocketEnd::Failed(failure) => connection_loss(failure),
        }
    }

    fn classify_close(&self, code: u16, reason: String) -> Loss {
        match code {
            CLOSE_TERMINAL_NOT_FOUND => Loss::Close(ClosedReason::TerminalEnded { reason }),
            CLOSE_TERMINAL_DETACHED => Loss::Close(ClosedReason::Detached { reason }),
            CLOSE_INTERNAL_ERROR => Loss::Fail(AttachFailure::ServerError { reason }),
            CLOSE_WRONG_REPLICA => {
                if self.options.slice_key.is_some() && !self.keyless {
                    Loss::Keyless(LinkError::SocketClosed { code, reason })
                } else {
                    Loss::Fail(AttachFailure::WrongReplica)
                }
            }
            CLOSE_POLICY_VIOLATION => {
                if reason == "authentication required" {
                    Loss::Fail(AttachFailure::AuthenticationRequired { detail: reason })
                } else {
                    Loss::Fail(AttachFailure::AccessDenied {
                        detail: reason,
                        read_only: self.options.read_only,
                    })
                }
            }
            code if is_transport_close(code) => {
                Loss::Retry(LinkError::SocketClosed { code, reason })
            }
            code => Loss::Close(ClosedReason::ServerClosed { code, reason }),
        }
    }

    fn connect(&mut self, out: &mut Vec<AttachOutput>) {
        let id = self.ids.attempt();
        self.attempt = Some(Attempt {
            id,
            opened_at_ms: None,
            sent_size: None,
        });
        let mut options = self.options.clone();
        if self.keyless {
            options.slice_key = None;
        }
        out.push(AttachOutput::Connect {
            attempt: id,
            options,
        });
    }

    fn end_attempt(
        &mut self,
        close_reason: Option<&str>,
        out: &mut Vec<AttachOutput>,
    ) -> Option<u64> {
        let attempt = self.attempt.take()?;
        if let Some(reason) = close_reason {
            out.push(AttachOutput::Close {
                attempt: attempt.id,
                code: CLIENT_DETACH_CODE,
                reason: reason.to_owned(),
            });
        }
        attempt.opened_at_ms
    }

    fn lose(&mut self, now_ms: u64, loss: Loss, close: bool, out: &mut Vec<AttachOutput>) {
        if self.attempt.is_none() {
            return;
        }
        let live_for_ms = self
            .end_attempt(close.then_some("client reconnecting"), out)
            .map(|opened_at| now_ms.saturating_sub(opened_at));
        let error = match loss {
            Loss::Fail(error) => return self.set_state(AttachState::Failed { error }, out),
            Loss::Close(reason) => return self.set_state(AttachState::Closed { reason }, out),
            Loss::Keyless(reason) => {
                self.keyless = true;
                self.set_state(
                    AttachState::Reconnecting {
                        reason,
                        failures: 0,
                        delay_ms: 0,
                    },
                    out,
                );
                return self.connect(out);
            }
            Loss::Retry(error) => error,
        };
        match self.retry.after_loss(&error, live_for_ms, &mut self.jitter) {
            RetryDecision::GiveUp => self.set_state(
                AttachState::Failed {
                    error: AttachFailure::Unrecoverable(error),
                },
                out,
            ),
            RetryDecision::Reconnect { failures, .. } if failures > self.config.max_reconnects => {
                self.set_state(
                    AttachState::Failed {
                        error: AttachFailure::ReconnectBudgetExhausted {
                            last: error,
                            attempts: failures - 1,
                        },
                    },
                    out,
                );
            }
            RetryDecision::Reconnect { delay_ms, failures } => {
                self.set_state(
                    AttachState::Reconnecting {
                        reason: error,
                        failures,
                        delay_ms,
                    },
                    out,
                );
                if delay_ms == 0 {
                    self.connect(out);
                } else {
                    let token = self.ids.timer(TimerKind::Reconnect);
                    self.reconnect_timer = Some(token);
                    out.push(AttachOutput::ScheduleTimer { token, delay_ms });
                }
            }
        }
    }

    fn set_state(&mut self, state: AttachState, out: &mut Vec<AttachOutput>) {
        if self.state != state {
            self.state = state.clone();
            out.push(AttachOutput::StateChanged { state });
        }
    }
}

fn connection_loss(failure: ConnectionFailure) -> Loss {
    match failure {
        ConnectionFailure::AuthenticationRequired { message } => {
            Loss::Fail(AttachFailure::AuthenticationRequired { detail: message })
        }
        failure @ ConnectionFailure::Transport(_) => Loss::Retry(LinkError::Connection(failure)),
    }
}

#[cfg(test)]
#[path = "attach_tests.rs"]
mod tests;
