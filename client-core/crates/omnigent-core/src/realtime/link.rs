//! Connection identity, timers, public connection state and failure classification, shared by the SSE and WebSocket machines.

use thiserror::Error;

use super::host::ConnectionFailure;
use crate::http::TransportError;
use crate::macros::{pub_enums, pub_structs};
use crate::sse::SseError;

/// Identifies one connection attempt.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub struct AttemptId(pub u64);

pub_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] pub enum TimerKind { Reconnect, Watchdog }
    #[derive(Debug, Clone, PartialEq, Eq)] pub enum ConnectionState {
        Idle, Connecting, Live,
        Reconnecting { reason: LinkError, failures: u32, delay_ms: u64 },
        Closed, Stopped, Failed { error: LinkError },
    }
    #[derive(Debug, Clone, PartialEq, Eq, Error)] pub enum HydrationFailure {
        #[error("snapshot request failed with HTTP {status}")] HttpStatus { status: u16 },
        #[error("snapshot request failed: {0}")] Connection(ConnectionFailure),
        #[error("snapshot response is malformed: {message}")] Malformed { message: String },
    }
    #[derive(Debug, Clone, PartialEq, Eq, Error)] pub enum LinkError {
        #[error("server answered HTTP {status}")] HttpStatus { status: u16 },
        #[error("stream response has content type {content_type:?}, not text/event-stream")] UnexpectedContentType { content_type: Option<String> },
        #[error("connection failed: {0}")] Connection(ConnectionFailure),
        #[error("stream ended without [DONE]")] EndOfStream,
        #[error("no data for {silent_ms} ms")] Stalled { silent_ms: u64 },
        #[error("event stream is malformed: {0}")] Sse(SseError),
        #[error("stream event is malformed: {message}")] MalformedEvent { message: String },
        #[error("socket closed by server with code {code}: {reason}")] SocketClosed { code: u16, reason: String },
        #[error("session-updates frame is malformed: {message}")] MalformedFrame { message: String },
        #[error("sending on socket failed: {0}")] SendFailed(TransportError),
        #[error("hydration failed: {0}")] Hydration(HydrationFailure),
        #[error("host transport contract violated: {message}")] HostContract { message: String },
    }
}

pub_structs! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] pub struct TimerToken { pub kind: TimerKind, pub id: u64 }
}

#[derive(Debug, Clone, Default)]
pub(crate) struct Ids {
    next_attempt: u64,
    next_timer: u64,
}

impl Ids {
    pub(crate) const fn attempt(&mut self) -> AttemptId {
        self.next_attempt += 1;
        AttemptId(self.next_attempt)
    }

    pub(crate) const fn timer(&mut self, kind: TimerKind) -> TimerToken {
        self.next_timer += 1;
        TimerToken {
            kind,
            id: self.next_timer,
        }
    }
}

pub(crate) const POLICY_VIOLATION: u16 = 1008;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Disposition {
    Retry,
    RetryNotFound,
    GiveUp,
}

impl LinkError {
    /// Whether this failure means the credentials were rejected and the user must sign in again: 401, 403, an auth challenge, or WS close 1008.
    #[must_use]
    pub const fn requires_sign_in(&self) -> bool {
        match self {
            Self::HttpStatus { status }
            | Self::Hydration(HydrationFailure::HttpStatus { status }) => {
                matches!(*status, 401 | 403)
            }
            Self::Connection(ConnectionFailure::AuthenticationRequired { .. })
            | Self::Hydration(HydrationFailure::Connection(
                ConnectionFailure::AuthenticationRequired { .. },
            )) => true,
            Self::SocketClosed { code, .. } => *code == POLICY_VIOLATION,
            _ => false,
        }
    }

    /// Whether the machine reconnects after this failure.
    #[must_use]
    pub const fn is_retryable(&self) -> bool {
        !matches!(self.disposition(), Disposition::GiveUp)
    }

    pub(crate) const fn disposition(&self) -> Disposition {
        match self {
            Self::HttpStatus { status }
            | Self::Hydration(HydrationFailure::HttpStatus { status }) => {
                status_disposition(*status)
            }
            Self::Connection(failure) | Self::Hydration(HydrationFailure::Connection(failure)) => {
                connection_disposition(failure)
            }
            Self::SocketClosed { code, .. } => {
                if *code == POLICY_VIOLATION {
                    Disposition::GiveUp
                } else {
                    Disposition::Retry
                }
            }
            Self::Hydration(HydrationFailure::Malformed { .. }) | Self::HostContract { .. } => {
                Disposition::GiveUp
            }
            Self::UnexpectedContentType { .. }
            | Self::EndOfStream
            | Self::Stalled { .. }
            | Self::Sse(_)
            | Self::MalformedEvent { .. }
            | Self::MalformedFrame { .. }
            | Self::SendFailed(_) => Disposition::Retry,
        }
    }
}

const fn status_disposition(status: u16) -> Disposition {
    match status {
        // Hosts never follow redirects. A redirect here is an auth layer bouncing to a login
        // page, and `NativeLab` treats it as `redirectNotAllowed`.
        300..=399 | 401 | 403 => Disposition::GiveUp,
        404 => Disposition::RetryNotFound,
        _ => Disposition::Retry,
    }
}

const fn connection_disposition(failure: &ConnectionFailure) -> Disposition {
    match failure {
        ConnectionFailure::AuthenticationRequired { .. }
        | ConnectionFailure::Transport(TransportError::Tls { .. } | TransportError::Cancelled) => {
            Disposition::GiveUp
        }
        ConnectionFailure::Transport(
            TransportError::Offline { .. }
            | TransportError::Timeout { .. }
            | TransportError::Other { .. },
        ) => Disposition::Retry,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::testing::{asserts, for_cases};

    #[test]
    fn link_errors_classify_retry_and_sign_in() {
        use {LinkError as E, TransportError as T};
        let tr = |e| E::Connection(ConnectionFailure::Transport(e));
        let s = || "x".to_owned();
        for status in [301, 307, 401, 403] {
            let e = E::HttpStatus { status };
            assert!(!e.is_retryable() && e.requires_sign_in() == matches!(status, 401 | 403));
        }
        for status in [400, 404, 429, 503] {
            assert!(E::HttpStatus { status }.is_retryable());
        }
        asserts! {
            tr(T::Offline { message: s() }).is_retryable();
            tr(T::Timeout { message: s() }).is_retryable();
            !tr(T::Tls { message: s() }).is_retryable() && !tr(T::Cancelled).is_retryable();
            E::Hydration(HydrationFailure::Connection(ConnectionFailure::AuthenticationRequired { message: s() })).requires_sign_in();
        }
        for_cases! { (err, sign_in) in {
            (E::Hydration(HydrationFailure::HttpStatus { status: 401 }), true);
            (E::Hydration(HydrationFailure::Malformed { message: s() }), false);
            (E::SocketClosed { code: 1008, reason: s() }, true);
            (E::HostContract { message: s() }, false);
        } { assert!(!err.is_retryable() && err.requires_sign_in() == sign_in); }}
        for_cases! { err in {
            E::EndOfStream; E::Stalled { silent_ms: 45_000 };
            E::UnexpectedContentType { content_type: Some("text/html".into()) };
            E::Sse(SseError::LineTooLong { line: 1, limit: 1 });
            E::MalformedEvent { message: s() }; E::SendFailed(T::Cancelled);
            E::SocketClosed { code: 1001, reason: String::new() };
        } { assert!(err.is_retryable() && !err.requires_sign_in(), "{err:?}"); }}
    }
}
