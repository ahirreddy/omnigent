//! The attach connection state machine.

use serde_json::{Map, Value};

use super::codec::{ClientFrame, FrameError, GridSize, ServerFrame};
use super::rest::AttachOptions;
use crate::http::TransportError;
use crate::macros::{pub_enums, pub_structs};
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

pub_structs! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq)] pub struct AttachConfig { pub retry: RetryConfig, pub max_reconnects: u32 }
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
    #[derive(Debug, Clone, PartialEq, Eq)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum), uniffi(name = "TerminalClosedReason"))] pub enum ClosedReason {
        TerminalEnded { reason: String }, Detached { reason: String }, ServerClosed { code: u16, reason: String }
    }
    #[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)] pub enum AttachFailure {
        #[error("sign in again to attach to this terminal: {detail}")] AuthenticationRequired { detail: String },
        #[error("not allowed to attach to this terminal: {detail}")] AccessDenied { detail: String, read_only: bool },
        #[error("the server could not attach the terminal: {reason}")] ServerError { reason: String },
        #[error("no server replica could reach this terminal's host")] WrongReplica,
        #[error("lost the terminal connection after {attempts} reconnect attempts: {last}")] ReconnectBudgetExhausted { last: LinkError, attempts: u32 },
        #[error("{0}")] Unrecoverable(LinkError)
    }
    #[derive(Debug, Clone, PartialEq, Eq)] pub enum AttachState {
        Idle, Connecting, Attached { read_only: bool }, Reconnecting { reason: LinkError, failures: u32, delay_ms: u64 },
        Closed { reason: ClosedReason }, Stopped, Failed { error: AttachFailure }
    }
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum), uniffi(name = "TerminalInputDropReason"))] pub enum DropReason { NotAttached, ReadOnly }
    #[derive(Debug, Clone, PartialEq, Eq)] pub enum AttachInput {
        Start, Stop, Foreground, Input { bytes: Vec<u8> }, Resize { size: GridSize },
        ConnectFailed { attempt: AttemptId, error: TransportError }, Opened { attempt: AttemptId },
        Message { attempt: AttemptId, message: SocketMessage }, Ended { attempt: AttemptId, end: SocketEnd },
        SendFailed { attempt: AttemptId, error: TransportError }, TimerFired { token: TimerToken }
    }
    #[derive(Debug, Clone, PartialEq, Eq)] pub enum AttachOutput {
        Connect { attempt: AttemptId, options: AttachOptions }, Send { attempt: AttemptId, message: SocketMessage },
        Close { attempt: AttemptId, code: u16, reason: String }, ScheduleTimer { token: TimerToken, delay_ms: u64 },
        CancelTimer { token: TimerToken }, StateChanged { state: AttachState }, ResetScreen, Output { bytes: Vec<u8> },
        TmuxReplies { queries: Vec<String> }, ClipboardWrite { data: Vec<u8> },
        UnknownFrame { frame_type: String, raw: Map<String, Value> }, FrameRejected { error: FrameError }, InputDropped { len: usize, reason: DropReason }
    }
}

impl AttachFailure {
    /// Whether the user must sign in again.
    #[must_use]
    pub const fn requires_sign_in(&self) -> bool {
        matches!(self, Self::AuthenticationRequired { .. })
    }
}

pub_structs! {
    #[derive(Debug, Clone)] struct Attempt { id: AttemptId, opened_at_ms: Option<u64>, sent_size: Option<GridSize> }
    /// Pure state machine for one terminal attach. See the [module docs](self).
    #[derive(Debug, Clone)] pub struct TerminalAttach<J> {
        config: AttachConfig, options: AttachOptions, keyless: bool, jitter: J, ids: Ids, retry: Retry,
        state: AttachState, attempt: Option<Attempt>, reconnect_timer: Option<TimerToken>, size: Option<GridSize>, ever_attached: bool,
    }
}

pub_enums! {
    enum Loss { Retry(LinkError), Fail(AttachFailure), Close(ClosedReason), Keyless(LinkError) }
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
            AttachInput::ConnectFailed { attempt, error } if self.is_current(attempt) => {
                self.lose(
                    now_ms,
                    connection_loss(ConnectionFailure::Transport(error)),
                    false,
                    &mut out,
                );
            }
            AttachInput::Opened { attempt } if self.is_current(attempt) => {
                self.opened(now_ms, &mut out);
            }
            AttachInput::Message { attempt, message } if self.is_current(attempt) => {
                self.message(now_ms, message, &mut out);
            }
            AttachInput::Ended { attempt, end } if self.is_current(attempt) => {
                let loss = self.classify_end(end);
                self.lose(now_ms, loss, false, &mut out);
            }
            AttachInput::SendFailed { attempt, error } if self.is_current(attempt) => {
                self.lose(
                    now_ms,
                    Loss::Retry(LinkError::SendFailed(error)),
                    true,
                    &mut out,
                );
            }
            AttachInput::TimerFired { token } if self.reconnect_timer == Some(token) => {
                self.reconnect_timer = None;
                self.connect(&mut out);
            }
            _ => {}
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
            return self.lose(
                now_ms,
                contract_loss("opened was reported twice for one socket"),
                true,
                out,
            );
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
            .is_some_and(|a| a.opened_at_ms.is_none())
        {
            return self.lose(
                now_ms,
                contract_loss("a message arrived before the socket opened"),
                true,
                out,
            );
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
            RetryDecision::GiveUp => self.fail(AttachFailure::Unrecoverable(error), out),
            RetryDecision::Reconnect { failures, .. } if failures > self.config.max_reconnects => {
                self.fail(
                    AttachFailure::ReconnectBudgetExhausted {
                        last: error,
                        attempts: failures - 1,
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

    fn fail(&mut self, error: AttachFailure, out: &mut Vec<AttachOutput>) {
        self.set_state(AttachState::Failed { error }, out);
    }

    fn set_state(&mut self, state: AttachState, out: &mut Vec<AttachOutput>) {
        if self.state != state {
            self.state = state.clone();
            out.push(AttachOutput::StateChanged { state });
        }
    }
}

fn contract_loss(message: &str) -> Loss {
    Loss::Fail(AttachFailure::Unrecoverable(LinkError::HostContract {
        message: message.to_owned(),
    }))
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
