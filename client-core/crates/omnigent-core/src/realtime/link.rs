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
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] pub enum TimerKind => "What a timer is for." {
        Reconnect => "The wait before the next connection attempt.",
        Watchdog => "The silence check: the SSE stall watchdog or the WS heartbeat watchdog.",
    }
}

pub_structs! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] pub struct TimerToken => "Identifies one scheduled timer." {
        pub kind: TimerKind => "What the timer is for.",
        pub id: u64 => "Unique per machine.",
    }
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

pub_enums! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub enum ConnectionState => "The user-visible state of one realtime connection." {
        Idle => "Never started.",
        Connecting => "The first attempt since `Start` is in flight.",
        Live => "The server proved the connection live: the ready heartbeat (SSE) or the first snapshot (WS).",
        Reconnecting { reason: LinkError => "Why the last attempt ended.", failures: u32 => "Consecutive failed attempts.", delay_ms: u64 => "The wait before the next attempt, in ms." } => "The connection was lost and another attempt is pending or in flight.",
        Closed => "SSE only: the server closed the stream on purpose with `[DONE]`.",
        Stopped => "The caller stopped the connection.",
        Failed { error: LinkError => "The failure." } => "A failure that retrying cannot fix.",
    }
    #[derive(Debug, Clone, PartialEq, Eq, Error)] pub enum HydrationFailure => "A snapshot (`GET /v1/sessions/{id}`) or history read failed during the hydration handoff." {
        #[error("snapshot request failed with HTTP {status}")] HttpStatus { status: u16 => "That status." } => "The server answered with a non-success status.",
        #[error("snapshot request failed: {0}")] Connection(ConnectionFailure) => "No response.",
        #[error("snapshot response is malformed: {message}")] Malformed { message: String => "Decoder detail." } => "The response could not be decoded.",
    }
    #[derive(Debug, Clone, PartialEq, Eq, Error)] pub enum LinkError => "Why a connection attempt ended." {
        #[error("server answered HTTP {status}")] HttpStatus { status: u16 => "That status." } => "The SSE open or the WS upgrade got this HTTP status.",
        #[error("stream response has content type {content_type:?}, not text/event-stream")] UnexpectedContentType { content_type: Option<String> => "The `Content-Type` header, if any." } => "SSE: a 2xx response that is not `text/event-stream`, for example a login page served by an auth proxy.",
        #[error("connection failed: {0}")] Connection(ConnectionFailure) => "No response, or the connection broke.",
        #[error("stream ended without [DONE]")] EndOfStream => "SSE: the body ended without `[DONE]`.",
        #[error("no data for {silent_ms} ms")] Stalled { silent_ms: u64 => "How long the connection was silent." } => "No bytes (SSE) or frames (WS) arrived within the watchdog window.",
        #[error("event stream is malformed: {0}")] Sse(SseError) => "SSE: the byte stream could not be framed.",
        #[error("stream event is malformed: {message}")] MalformedEvent { message: String => "Detail, including the decoder's message." } => "SSE: a frame's `data` was not a JSON object with a string `type`.",
        #[error("socket closed by server with code {code}: {reason}")] SocketClosed { code: u16 => "The close code.", reason: String => "The close reason." } => "WS: the server sent a close frame.",
        #[error("session-updates frame is malformed: {message}")] MalformedFrame { message: String => "Detail, including the decoder's message." } => "WS: an inbound frame could not be decoded.",
        #[error("sending on socket failed: {0}")] SendFailed(TransportError) => "WS: sending a frame failed.",
        #[error("hydration failed: {0}")] Hydration(HydrationFailure) => "SSE: the hydration handoff failed while the stream was open.",
        #[error("host transport contract violated: {message}")] HostContract { message: String => "What happened." } => "The host broke the sink contract, for example by finishing without a response head.",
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

    #[test]
    fn link_errors_classify_retry_and_sign_in() {
        use LinkError as E;
        use TransportError as T;
        for status in [301, 307, 401, 403] {
            let e = E::HttpStatus { status };
            assert!(!e.is_retryable() && e.requires_sign_in() == matches!(status, 401 | 403));
        }
        for status in [400, 404, 429, 503] {
            assert!(E::HttpStatus { status }.is_retryable());
        }
        let tr = |e| E::Connection(ConnectionFailure::Transport(e));
        let s = || "x".to_owned();
        assert!(tr(T::Offline { message: s() }).is_retryable());
        assert!(tr(T::Timeout { message: s() }).is_retryable());
        assert!(!tr(T::Tls { message: s() }).is_retryable() && !tr(T::Cancelled).is_retryable());
        let auth = ConnectionFailure::AuthenticationRequired { message: s() };
        assert!(E::Hydration(HydrationFailure::Connection(auth)).requires_sign_in());
        let h401 = E::Hydration(HydrationFailure::HttpStatus { status: 401 });
        let hmal = E::Hydration(HydrationFailure::Malformed { message: s() });
        let c1008 = E::SocketClosed {
            code: 1008,
            reason: s(),
        };
        for (err, sign_in) in [
            (h401, true),
            (hmal, false),
            (c1008, true),
            (E::HostContract { message: s() }, false),
        ] {
            assert!(!err.is_retryable() && err.requires_sign_in() == sign_in);
        }
        let ct = E::UnexpectedContentType {
            content_type: Some("text/html".into()),
        };
        let c1001 = E::SocketClosed {
            code: 1001,
            reason: String::new(),
        };
        for err in [
            E::EndOfStream,
            E::Stalled { silent_ms: 45_000 },
            ct,
            E::Sse(SseError::LineTooLong { line: 1, limit: 1 }),
            E::MalformedEvent { message: s() },
            E::SendFailed(T::Cancelled),
            c1001,
        ] {
            assert!(err.is_retryable() && !err.requires_sign_in(), "{err:?}");
        }
    }
}
