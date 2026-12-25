//! Host traits for long-lived connections, clocks and timers.

use std::fmt;
use std::future::Future;

use crate::http::{HttpHeader, HttpRequest, TransportError};
use crate::macros::{pub_enums, pub_structs};

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct StreamResponseHead => "Status and headers of an event-stream response." {
        pub status: u16 => "HTTP status code.",
        pub headers: Vec<HttpHeader> => "Response headers, in order.",
    }
}

impl StreamResponseHead {
    /// First header named `name`, compared case-insensitively.
    #[must_use]
    pub fn header(&self, name: &str) -> Option<&str> {
        self.headers
            .iter()
            .find(|header| header.name.eq_ignore_ascii_case(name))
            .map(|header| header.value.as_str())
    }
}

pub_enums! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub enum ConnectionFailure => "A connection that failed with no HTTP response to show for it." {
        Transport(TransportError) => "The transport failed.",
        AuthenticationRequired { message: String => "Host-provided detail." } => "The platform demanded credentials the core never supplies, for example an HTTP auth challenge (`URLError.userAuthenticationRequired` or `.userCancelledAuthentication`).",
    }
}

impl fmt::Display for ConnectionFailure {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Transport(error) => error.fmt(f),
            Self::AuthenticationRequired { message } => {
                write!(f, "authentication required: {message}")
            }
        }
    }
}

/// Receives one event-stream response, in order: `response`, then `chunk`*, then `finish`.
pub trait ByteSink {
    /// The response head.
    fn response(&self, head: StreamResponseHead);
    /// Body bytes exactly as received.
    fn chunk(&self, bytes: Vec<u8>);
    /// The end of the stream: `Ok(())` at EOF, `Err` when the connection failed.
    fn finish(&self, result: Result<(), ConnectionFailure>);
}

/// A running request the core can cancel.
pub trait StreamHandle {
    /// Stops the request.
    fn cancel(&self);
}

/// Opens long-lived HTTP responses whose body is pushed into a [`ByteSink`].
pub trait EventStreamTransport {
    /// The handle used to cancel one stream.
    type Handle: StreamHandle;

    /// Starts `request` and resolves once it is in flight.
    fn open(
        &self,
        request: HttpRequest,
        sink: Box<dyn ByteSink>,
    ) -> impl Future<Output = Result<Self::Handle, TransportError>>;
}

pub_enums! {
    #[derive(Debug, Clone, PartialEq, Eq)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum SocketMessage => "One WebSocket data frame." {
        Text(#[cfg_attr(feature = "uniffi", uniffi(name = "text"))] String) => "A text frame.",
        Binary(#[cfg_attr(feature = "uniffi", uniffi(name = "bytes"))] Vec<u8>) => "A binary frame.",
    }
    #[derive(Debug, Clone, PartialEq, Eq)] pub enum SocketEnd => "How a WebSocket connection ended." {
        Closed { code: u16 => "The close code, or 1005 when the frame carried none.", reason: String => "The close reason, possibly empty." } => "The server sent a close frame.",
        HandshakeRejected { status: u16 => "That response's status." } => "The upgrade request got an HTTP response other than 101.",
        Failed(ConnectionFailure) => "The connection failed before or after the handshake, without a close frame.",
    }
}

/// Receives one WebSocket connection's events, in order: `opened`, then `message`*, then `ended`.
pub trait MessageSink {
    /// The 101 handshake completed.
    fn opened(&self);
    /// One inbound data frame.
    fn message(&self, message: SocketMessage);
    /// The connection is over.
    fn ended(&self, end: SocketEnd);
}

/// An open WebSocket the core can write to or close.
pub trait WebSocketHandle {
    /// Sends one text frame.
    fn send_text(&self, text: String) -> impl Future<Output = Result<(), TransportError>>;
    /// Sends one binary frame (terminal input).
    fn send_binary(&self, bytes: Vec<u8>) -> impl Future<Output = Result<(), TransportError>>;
    /// Starts the closing handshake with `code` and `reason`.
    fn close(&self, code: u16, reason: String);
}

/// Opens WebSocket connections whose events are pushed into a [`MessageSink`].
pub trait WebSocketTransport {
    /// The handle for one socket.
    type Socket: WebSocketHandle;

    /// Starts the upgrade `request` (its URL uses `ws` or `wss`) and resolves once it is in flight.
    fn connect(
        &self,
        request: HttpRequest,
        sink: Box<dyn MessageSink>,
    ) -> impl Future<Output = Result<Self::Socket, TransportError>>;
}

/// Monotonic time.
pub trait Clock {
    /// Milliseconds since an arbitrary fixed origin.
    fn now_ms(&self) -> u64;
}

/// Timers.
pub trait Scheduler {
    /// Resolves after at least `delay_ms`.
    fn sleep(&self, delay_ms: u64) -> impl Future<Output = ()>;
}
