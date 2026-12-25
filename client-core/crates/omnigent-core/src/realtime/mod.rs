//! Session stream and session-updates realtime state machines.

pub mod backoff;
pub mod host;
pub mod link;
pub mod stream;
pub mod updates;

#[cfg(test)]
pub mod test_support;

pub use backoff::{BackoffConfig, JitterSource, RetryConfig, SplitMix64};
pub use host::{
    ByteSink, Clock, ConnectionFailure, EventStreamTransport, MessageSink, Scheduler, SocketEnd,
    SocketMessage, StreamHandle, StreamResponseHead, WebSocketHandle, WebSocketTransport,
};
pub use link::{AttemptId, ConnectionState, HydrationFailure, LinkError, TimerKind, TimerToken};
pub use stream::{SessionStream, StreamConfig, StreamEvent, StreamInput, StreamOutput};
pub use updates::{
    MAX_WATCHED_SESSIONS, SessionRow, SessionUpdates, UpdatesConfig, UpdatesError, UpdatesFrame,
    UpdatesInput, UpdatesOutput, WatchError, WatchSet,
};
