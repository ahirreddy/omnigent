//! `GET /v1/sessions/{id}/stream` connection state machine.
//!
//! [`SessionStream`] owns one session's live tail across reconnects. It parses SSE bytes
//! itself, using [`crate::sse::SseParser`], so chunk boundaries never matter to its callers.
//!
//! Behaviour, from `docs/wire-contract.md` §3 and §5.9:
//!
//! - **Open.** A 2xx `text/event-stream` response is accepted. A 3xx, 401 or 403 fails for good
//!   (401 and 403 ask for sign-in again). A 404 is retried up to
//!   [`super::RetryConfig::max_not_found_retries`] times in a row, and any other answer that
//!   refuses the request itself (see [`is_refusal`]) up to
//!   [`StreamConfig::max_refused_retries`] times in a row, then fails with that status so the
//!   user sees it. Any other status, or a 2xx with another content type, retries with backoff.
//! - **Ready.** The first decoded event is the server's ready `session.heartbeat` on a current
//!   server, though any event counts. It moves the stream to [`ConnectionState::Live`] and
//!   emits [`StreamOutput::Ready`]. Heartbeats (`session.heartbeat`, `response.heartbeat`) only
//!   prove liveness and are not forwarded. Every other event is forwarded as
//!   [`StreamOutput::Event`].
//! - **`[DONE]` vs EOF.** `data: [DONE]` is an intentional close: the attempt is cancelled and
//!   the stream becomes [`ConnectionState::Closed`] with no reconnect. EOF without `[DONE]` (a
//!   server shutdown, a subscriber overflow, a proxy recycle) reconnects.
//! - **Stall watchdog.** If no byte arrives for [`StreamConfig::stall_timeout_ms`] (45 s, three
//!   missed 15 s heartbeats), the attempt is cancelled and reconnected. The watchdog also
//!   covers an open that never gets a response.
//! - **Backoff.** See [`super::backoff`]: losing a stream that was live for at least 5 s
//!   reconnects immediately. Otherwise the jittered 250 ms to 5 s ramp applies.
//! - **Resume.** When the app comes back, [`StreamInput::Resume`] makes a pending reconnect now
//!   and replaces a live stream silent for [`StreamConfig::stale_after_ms`] (35 s).
//! - **Malformed input.** A framing error or an event whose data is not a JSON object with a
//!   `type` ends the attempt, and a fresh connection resynchronises it. It is never skipped.

use serde_json::{Map, Value};

use super::backoff::{JitterSource, Retry, RetryConfig, RetryDecision};
use super::host::{ConnectionFailure, StreamResponseHead};
use super::link::{
    AttemptId, ConnectionState, HydrationFailure, Ids, LinkError, TimerKind, TimerToken,
};
use crate::http::TransportError;
use crate::sse::{SseEvent, SseLimits, SseParser};

/// Event types that only prove the stream is alive.
pub const HEARTBEAT_EVENT_TYPES: [&str; 2] = ["session.heartbeat", "response.heartbeat"];

/// Tunables for [`SessionStream`].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct StreamConfig {
    /// Reconnect policy.
    pub retry: RetryConfig,
    /// Silence, in ms, after which the stream is declared stalled. The default is 45 s
    /// (`SSE_STALL_TIMEOUT_MS` in `web/src/lib/sse.ts`).
    pub stall_timeout_ms: u64,
    /// SSE line and event caps.
    pub limits: SseLimits,
    /// Consecutive refusals of the request itself (a 4xx waiting cannot change, such as 400)
    /// retried before the stream fails. A replica rollout answers 400 for a few attempts; a
    /// request the server will never take must not be repeated forever. The default is 10.
    pub max_refused_retries: u32,
    /// Silence, in ms, after which [`StreamInput::Resume`] replaces a live stream: it may have
    /// died while the device slept. The default is 35 s (`SSE_STALE_RECYCLE_MS` in
    /// `web/src/store/chatStore.ts`), a little over two 15 s heartbeats.
    pub stale_after_ms: u64,
}

impl Default for StreamConfig {
    fn default() -> Self {
        Self {
            retry: RetryConfig::default(),
            stall_timeout_ms: 45_000,
            limits: SseLimits::default(),
            max_refused_retries: 10,
            stale_after_ms: 35_000,
        }
    }
}

/// Whether `status` refuses the request itself: a client error other than the ones with their
/// own rule (401 and 403 fail at once, 404 has its own run) or that ask to try later (408, 425,
/// 429).
#[must_use]
pub const fn is_refusal(status: u16) -> bool {
    matches!(status, 400..=499) && !matches!(status, 401 | 403 | 404 | 408 | 425 | 429)
}

/// One decoded stream event. `data` is the SSE `data:` JSON object, and it always holds a
/// string `type` equal to `event_type`. When the server omitted `type`, it is filled in from
/// the SSE `event:` name.
///
/// Wave 1 decodes this into WP1's typed `ServerStreamEvent` (unknown types become
/// `Unknown { type, raw }`). Until then consumers read the JSON directly.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct StreamEvent {
    /// The event type, for example `response.output_text.delta`.
    pub event_type: String,
    /// The full payload, including `type`.
    pub data: Map<String, Value>,
}

impl StreamEvent {
    /// Whether this event only proves liveness.
    #[must_use]
    pub fn is_heartbeat(&self) -> bool {
        HEARTBEAT_EVENT_TYPES.contains(&self.event_type.as_str())
    }

    /// The payload as a JSON value.
    #[must_use]
    pub fn into_value(self) -> Value {
        Value::Object(self.data)
    }

    /// Decodes one SSE event.
    ///
    /// # Errors
    ///
    /// Returns a description when `data` is not a JSON object, when its `type` is not a string,
    /// or when the frame has neither a `type` nor an `event:` name.
    pub fn decode(event: SseEvent) -> Result<Self, String> {
        let name = event.event.as_deref().unwrap_or("unnamed");
        let value: Value = serde_json::from_str(&event.data)
            .map_err(|error| format!("{name} frame data is not JSON: {error}"))?;
        let Value::Object(mut data) = value else {
            return Err(format!("{name} frame data is not a JSON object"));
        };
        let event_type = match data.get("type") {
            Some(Value::String(event_type)) => event_type.clone(),
            Some(other) => {
                return Err(format!("{name} frame has a non-string type: {other}"));
            }
            None => {
                let Some(event_type) = event.event else {
                    return Err("frame has neither an event name nor a data type".to_owned());
                };
                data.insert("type".to_owned(), Value::String(event_type.clone()));
                event_type
            }
        };
        Ok(Self { event_type, data })
    }
}

/// Inputs to [`SessionStream::handle`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum StreamInput {
    /// Start (or restart after `Stopped`, `Closed` or `Failed`) with a fresh backoff ramp. This
    /// does nothing while already connecting, live or reconnecting.
    Start,
    /// The app is back (foreground, wake, network restored): what ended starts as with
    /// [`Self::Start`], a pending reconnect is made now, and a live stream silent for
    /// [`StreamConfig::stale_after_ms`] is replaced. An attempt in flight is left alone.
    Resume,
    /// Stop and cancel everything.
    Stop,
    /// [`super::EventStreamTransport::open`] resolved `Err`.
    OpenFailed {
        /// The attempt it was opening.
        attempt: AttemptId,
        /// The host's error.
        error: TransportError,
    },
    /// [`super::ByteSink::response`].
    Response {
        /// The attempt the sink belongs to.
        attempt: AttemptId,
        /// Status and headers.
        head: StreamResponseHead,
    },
    /// [`super::ByteSink::chunk`].
    Chunk {
        /// The attempt the sink belongs to.
        attempt: AttemptId,
        /// Body bytes.
        bytes: Vec<u8>,
    },
    /// [`super::ByteSink::finish`].
    Finished {
        /// The attempt the sink belongs to.
        attempt: AttemptId,
        /// EOF or the failure.
        result: Result<(), ConnectionFailure>,
    },
    /// The hydration handoff for this attempt failed. Transient failures reconnect the stream;
    /// 401 and 403 fail it.
    HydrationFailed {
        /// The attempt whose [`StreamOutput::Ready`] started the hydration.
        attempt: AttemptId,
        /// What went wrong.
        failure: HydrationFailure,
    },
    /// A timer scheduled with [`StreamOutput::ScheduleTimer`] fired.
    TimerFired {
        /// Its token.
        token: TimerToken,
    },
}

/// Work for the driver, returned by [`SessionStream::handle`] in execution order.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum StreamOutput {
    /// Build the stream request (with fresh credentials) and open it with a sink for `attempt`.
    Open {
        /// The new attempt.
        attempt: AttemptId,
    },
    /// Cancel the stream opened for `attempt`.
    Cancel {
        /// The attempt to cancel.
        attempt: AttemptId,
    },
    /// Deliver [`StreamInput::TimerFired`] with `token` after `delay_ms`.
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
    /// The attempt is live: the server registered the subscriber. This is where the hydration
    /// handoff starts.
    Ready {
        /// The live attempt.
        attempt: AttemptId,
        /// An earlier attempt of this machine was live, so events may have been missed and
        /// history must be reconciled (contract §5.2).
        resumed: bool,
    },
    /// A stream event, in arrival order. Heartbeats are not forwarded.
    Event {
        /// The attempt it arrived on.
        attempt: AttemptId,
        /// The event.
        event: StreamEvent,
    },
}

#[derive(Debug, Clone)]
struct Attempt {
    id: AttemptId,
    parser: SseParser,
    accepted: bool,
    ready_at_ms: Option<u64>,
    last_activity_ms: u64,
    watchdog: Option<TimerToken>,
}

/// Pure state machine for one session's SSE stream. See the [module docs](self).
#[derive(Debug, Clone)]
pub struct SessionStream<J> {
    config: StreamConfig,
    jitter: J,
    ids: Ids,
    retry: Retry,
    state: ConnectionState,
    attempt: Option<Attempt>,
    reconnect_timer: Option<TimerToken>,
    ever_ready: bool,
    /// Opens refused in a row (see [`is_refusal`]).
    refusals: u32,
}

impl<J: JitterSource> SessionStream<J> {
    /// An idle machine. Nothing happens until [`StreamInput::Start`].
    pub fn new(config: StreamConfig, jitter: J) -> Self {
        Self {
            config,
            jitter,
            ids: Ids::default(),
            retry: Retry::new(config.retry),
            state: ConnectionState::Idle,
            attempt: None,
            reconnect_timer: None,
            ever_ready: false,
            refusals: 0,
        }
    }

    /// The current public state.
    pub const fn state(&self) -> &ConnectionState {
        &self.state
    }

    /// The attempt in flight, if any.
    pub fn current_attempt(&self) -> Option<AttemptId> {
        self.attempt.as_ref().map(|attempt| attempt.id)
    }

    /// Applies one input at `now_ms` (from the host [`super::Clock`]) and returns the work it
    /// causes, in order. Inputs for a stale attempt or timer return nothing.
    pub fn handle(&mut self, now_ms: u64, input: StreamInput) -> Vec<StreamOutput> {
        let mut out = Vec::new();
        match input {
            StreamInput::Start => self.start(now_ms, &mut out),
            StreamInput::Resume => self.resume(now_ms, &mut out),
            StreamInput::Stop => self.stop(&mut out),
            StreamInput::OpenFailed { attempt, error } => {
                if self.is_current(attempt) {
                    let error = LinkError::Connection(ConnectionFailure::Transport(error));
                    self.lose(now_ms, error, false, &mut out);
                }
            }
            StreamInput::Response { attempt, head } => {
                if self.is_current(attempt) {
                    self.on_response(now_ms, &head, &mut out);
                }
            }
            StreamInput::Chunk { attempt, bytes } => {
                if self.is_current(attempt) {
                    self.on_chunk(now_ms, &bytes, &mut out);
                }
            }
            StreamInput::Finished { attempt, result } => {
                if self.is_current(attempt) {
                    self.on_finished(now_ms, result, &mut out);
                }
            }
            StreamInput::HydrationFailed { attempt, failure } => {
                if self.is_current(attempt) {
                    self.lose(now_ms, LinkError::Hydration(failure), true, &mut out);
                }
            }
            StreamInput::TimerFired { token } => self.on_timer(now_ms, token, &mut out),
        }
        out
    }

    fn is_current(&self, attempt: AttemptId) -> bool {
        self.current_attempt() == Some(attempt)
    }

    fn start(&mut self, now_ms: u64, out: &mut Vec<StreamOutput>) {
        match self.state {
            ConnectionState::Connecting
            | ConnectionState::Live
            | ConnectionState::Reconnecting { .. } => {}
            ConnectionState::Idle
            | ConnectionState::Closed
            | ConnectionState::Stopped
            | ConnectionState::Failed { .. } => {
                self.retry.reset();
                self.refusals = 0;
                self.set_state(ConnectionState::Connecting, out);
                self.open_attempt(now_ms, out);
            }
        }
    }

    fn resume(&mut self, now_ms: u64, out: &mut Vec<StreamOutput>) {
        if let Some(token) = self.reconnect_timer.take() {
            out.push(StreamOutput::CancelTimer { token });
            self.open_attempt(now_ms, out);
            return;
        }
        let stale_silence = self
            .attempt
            .as_ref()
            .filter(|attempt| attempt.ready_at_ms.is_some())
            .map(|attempt| now_ms.saturating_sub(attempt.last_activity_ms))
            .filter(|silent_ms| *silent_ms >= self.config.stale_after_ms);
        if let Some(silent_ms) = stale_silence {
            self.lose(now_ms, LinkError::Stalled { silent_ms }, true, out);
            return;
        }
        self.start(now_ms, out);
    }

    fn stop(&mut self, out: &mut Vec<StreamOutput>) {
        self.end_attempt(true, out);
        if let Some(token) = self.reconnect_timer.take() {
            out.push(StreamOutput::CancelTimer { token });
        }
        self.set_state(ConnectionState::Stopped, out);
    }

    fn on_response(&mut self, now_ms: u64, head: &StreamResponseHead, out: &mut Vec<StreamOutput>) {
        let Some(attempt) = self.attempt.as_mut() else {
            return;
        };
        attempt.last_activity_ms = now_ms;
        let error = if attempt.accepted {
            Some(LinkError::HostContract {
                message: "a second response head arrived for one stream".to_owned(),
            })
        } else if !(200..=299).contains(&head.status) {
            Some(LinkError::HttpStatus {
                status: head.status,
            })
        } else {
            let content_type = head.header("content-type");
            let is_event_stream = content_type.is_some_and(|value| {
                value
                    .split(';')
                    .next()
                    .is_some_and(|media| media.trim().eq_ignore_ascii_case("text/event-stream"))
            });
            (!is_event_stream).then(|| LinkError::UnexpectedContentType {
                content_type: content_type.map(str::to_owned),
            })
        };
        match error {
            Some(error) => self.lose(now_ms, error, true, out),
            None => attempt.accepted = true,
        }
    }

    fn on_chunk(&mut self, now_ms: u64, bytes: &[u8], out: &mut Vec<StreamOutput>) {
        let Some(attempt) = self.attempt.as_mut() else {
            return;
        };
        if !attempt.accepted {
            let error = LinkError::HostContract {
                message: "body bytes arrived before an accepted response head".to_owned(),
            };
            self.lose(now_ms, error, true, out);
            return;
        }
        if bytes.is_empty() {
            return;
        }
        attempt.last_activity_ms = now_ms;
        let id = attempt.id;
        let mut events = Vec::new();
        let parsed = attempt.parser.push(bytes, &mut events);
        for sse in events {
            if sse.is_done() {
                self.end_attempt(true, out);
                self.set_state(ConnectionState::Closed, out);
                return;
            }
            match StreamEvent::decode(sse) {
                Ok(event) => {
                    self.mark_ready(now_ms, out);
                    if !event.is_heartbeat() {
                        out.push(StreamOutput::Event { attempt: id, event });
                    }
                }
                Err(message) => {
                    self.lose(now_ms, LinkError::MalformedEvent { message }, true, out);
                    return;
                }
            }
        }
        if let Err(error) = parsed {
            self.lose(now_ms, LinkError::Sse(error), true, out);
        }
    }

    fn on_finished(
        &mut self,
        now_ms: u64,
        result: Result<(), ConnectionFailure>,
        out: &mut Vec<StreamOutput>,
    ) {
        let accepted = self
            .attempt
            .as_ref()
            .is_some_and(|attempt| attempt.accepted);
        let error = match result {
            Ok(()) if accepted => LinkError::EndOfStream,
            Ok(()) => LinkError::HostContract {
                message: "stream finished without an accepted response head".to_owned(),
            },
            Err(failure) => LinkError::Connection(failure),
        };
        self.lose(now_ms, error, false, out);
    }

    fn on_timer(&mut self, now_ms: u64, token: TimerToken, out: &mut Vec<StreamOutput>) {
        if self.reconnect_timer == Some(token) {
            self.reconnect_timer = None;
            self.open_attempt(now_ms, out);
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
        if silent_ms >= self.config.stall_timeout_ms {
            self.lose(now_ms, LinkError::Stalled { silent_ms }, true, out);
        } else {
            // Fired early relative to the latest activity: wait out the remainder.
            let token = self.ids.timer(TimerKind::Watchdog);
            attempt.watchdog = Some(token);
            out.push(StreamOutput::ScheduleTimer {
                token,
                delay_ms: self.config.stall_timeout_ms - silent_ms,
            });
        }
    }

    fn mark_ready(&mut self, now_ms: u64, out: &mut Vec<StreamOutput>) {
        let Some(attempt) = self.attempt.as_mut() else {
            return;
        };
        if attempt.ready_at_ms.is_some() {
            return;
        }
        attempt.ready_at_ms = Some(now_ms);
        let id = attempt.id;
        self.retry.on_live();
        self.set_state(ConnectionState::Live, out);
        out.push(StreamOutput::Ready {
            attempt: id,
            resumed: self.ever_ready,
        });
        self.ever_ready = true;
    }

    fn open_attempt(&mut self, now_ms: u64, out: &mut Vec<StreamOutput>) {
        let id = self.ids.attempt();
        let watchdog = self.ids.timer(TimerKind::Watchdog);
        self.attempt = Some(Attempt {
            id,
            parser: SseParser::with_limits(self.config.limits),
            accepted: false,
            ready_at_ms: None,
            last_activity_ms: now_ms,
            watchdog: Some(watchdog),
        });
        out.push(StreamOutput::Open { attempt: id });
        out.push(StreamOutput::ScheduleTimer {
            token: watchdog,
            delay_ms: self.config.stall_timeout_ms,
        });
    }

    /// Drops the current attempt. Returns when it went live, if it did.
    fn end_attempt(&mut self, cancel: bool, out: &mut Vec<StreamOutput>) -> Option<u64> {
        let attempt = self.attempt.take()?;
        if cancel {
            out.push(StreamOutput::Cancel {
                attempt: attempt.id,
            });
        }
        if let Some(token) = attempt.watchdog {
            out.push(StreamOutput::CancelTimer { token });
        }
        attempt.ready_at_ms
    }

    /// Ends the current attempt because of `error`, then reconnects or fails.
    fn lose(&mut self, now_ms: u64, error: LinkError, cancel: bool, out: &mut Vec<StreamOutput>) {
        if self.attempt.is_none() {
            return;
        }
        let live_for_ms = self
            .end_attempt(cancel, out)
            .map(|ready_at| now_ms.saturating_sub(ready_at));
        let refused = matches!(
            error,
            LinkError::HttpStatus { status }
            | LinkError::Hydration(HydrationFailure::HttpStatus { status })
                if is_refusal(status)
        );
        self.refusals = if refused {
            self.refusals.saturating_add(1)
        } else {
            0
        };
        if self.refusals > self.config.max_refused_retries {
            // The server keeps refusing this request: say so instead of asking again.
            self.set_state(ConnectionState::Failed { error }, out);
            return;
        }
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
                    self.open_attempt(now_ms, out);
                } else {
                    let token = self.ids.timer(TimerKind::Reconnect);
                    self.reconnect_timer = Some(token);
                    out.push(StreamOutput::ScheduleTimer { token, delay_ms });
                }
            }
        }
    }

    fn set_state(&mut self, state: ConnectionState, out: &mut Vec<StreamOutput>) {
        if self.state != state {
            self.state = state.clone();
            out.push(StreamOutput::StateChanged { state });
        }
    }
}

#[cfg(test)]
mod tests {
    use proptest::prelude::*;

    use super::*;
    use crate::http::HttpHeader;
    use crate::realtime::test_support::{FixedJitter, recorded_sse_stream};
    use crate::sse::SseError;

    const HEARTBEAT: &[u8] =
        b"event: session.heartbeat\ndata: {\"type\": \"session.heartbeat\", \"server_time\": null}\n\n";

    struct Harness {
        machine: SessionStream<FixedJitter>,
        now: u64,
    }

    impl Harness {
        fn new() -> Self {
            Self::with_config(StreamConfig::default())
        }

        fn with_config(config: StreamConfig) -> Self {
            Self {
                machine: SessionStream::new(config, FixedJitter(0)),
                now: 1_000,
            }
        }

        fn run(&mut self, input: StreamInput) -> Vec<StreamOutput> {
            self.machine.handle(self.now, input)
        }

        fn advance(&mut self, ms: u64) {
            self.now += ms;
        }

        fn attempt(&self) -> AttemptId {
            self.machine
                .current_attempt()
                .expect("an attempt in flight")
        }

        fn respond(&mut self, status: u16, content_type: &str) -> Vec<StreamOutput> {
            let attempt = self.attempt();
            self.run(StreamInput::Response {
                attempt,
                head: head(status, content_type),
            })
        }

        fn chunk(&mut self, bytes: &[u8]) -> Vec<StreamOutput> {
            let attempt = self.attempt();
            self.run(StreamInput::Chunk {
                attempt,
                bytes: bytes.to_vec(),
            })
        }

        fn finish(&mut self, result: Result<(), ConnectionFailure>) -> Vec<StreamOutput> {
            let attempt = self.attempt();
            self.run(StreamInput::Finished { attempt, result })
        }

        fn live(&mut self) -> AttemptId {
            self.run(StreamInput::Start);
            self.accept_and_ready()
        }

        fn accept_and_ready(&mut self) -> AttemptId {
            assert_eq!(self.respond(200, "text/event-stream; charset=utf-8"), []);
            let attempt = self.attempt();
            let outputs = self.chunk(HEARTBEAT);
            assert!(outputs.contains(&StreamOutput::Ready {
                attempt,
                resumed: attempt.0 > 1
            }));
            attempt
        }
    }

    fn head(status: u16, content_type: &str) -> StreamResponseHead {
        StreamResponseHead {
            status,
            headers: vec![HttpHeader::new("Content-Type", content_type)],
        }
    }

    fn events(outputs: &[StreamOutput]) -> Vec<&StreamEvent> {
        outputs
            .iter()
            .filter_map(|o| match o {
                StreamOutput::Event { event, .. } => Some(event),
                _ => None,
            })
            .collect()
    }

    fn scheduled(outputs: &[StreamOutput], kind: TimerKind) -> Vec<(TimerToken, u64)> {
        outputs
            .iter()
            .filter_map(|o| match o {
                StreamOutput::ScheduleTimer { token, delay_ms } if token.kind == kind => {
                    Some((*token, *delay_ms))
                }
                _ => None,
            })
            .collect()
    }

    fn opens(outputs: &[StreamOutput]) -> Vec<AttemptId> {
        outputs
            .iter()
            .filter_map(|o| match o {
                StreamOutput::Open { attempt } => Some(*attempt),
                _ => None,
            })
            .collect()
    }

    fn last_state(outputs: &[StreamOutput]) -> Option<&ConnectionState> {
        outputs.iter().rev().find_map(|o| match o {
            StreamOutput::StateChanged { state } => Some(state),
            _ => None,
        })
    }

    fn offline() -> ConnectionFailure {
        ConnectionFailure::Transport(TransportError::Offline {
            message: "The network connection was lost.".into(),
        })
    }

    #[test]
    fn start_recorded_turn_heartbeats_and_done_lifecycle() {
        let recorded = recorded_sse_stream("recorded-turn-text-tool-completion.jsonl");
        let mut harness = Harness::new();
        let start = harness.run(StreamInput::Start);
        assert_eq!(opens(&start), [AttemptId(1)]);
        assert_eq!(scheduled(&start, TimerKind::Watchdog)[0].1, 45_000);
        assert_eq!(harness.run(StreamInput::Start), []);

        assert_eq!(harness.respond(200, "text/event-stream"), []);
        let outputs = harness.chunk(&recorded.bytes);
        assert!(outputs.contains(&StreamOutput::Ready {
            attempt: AttemptId(1),
            resumed: false
        }));
        let expected_count = recorded
            .frames
            .iter()
            .filter(|f| f.event != "session.heartbeat")
            .count();
        assert_eq!(events(&outputs).len(), expected_count);
        assert_eq!(
            harness.chunk(
                b"event: response.heartbeat\ndata: {\"type\":\"response.heartbeat\"}\n\n: ping\n\n"
            ),
            []
        );

        let done = harness.chunk(
            b"event: session.status\ndata: {\"type\":\"session.status\",\"status\":\"idle\"}\n\n\
              data: [DONE]\n\nevent: session.status\ndata: {\"type\":\"session.status\"}\n\n",
        );
        assert_eq!(events(&done).len(), 1);
        assert_eq!(last_state(&done), Some(&ConnectionState::Closed));
        assert_eq!(scheduled(&done, TimerKind::Reconnect), []);
        // Reopening after [DONE] starts a fresh attempt.
        assert_eq!(opens(&harness.run(StreamInput::Start)), [AttemptId(2)]);
    }

    #[test]
    fn terminal_http_tls_auth_and_host_contract_failures_do_not_retry() {
        for status in [302, 401, 403] {
            let mut harness = Harness::new();
            let start = harness.run(StreamInput::Start);
            let watchdog = scheduled(&start, TimerKind::Watchdog)[0].0;
            let outputs = harness.respond(status, "application/json");
            assert_eq!(
                last_state(&outputs),
                Some(&ConnectionState::Failed {
                    error: LinkError::HttpStatus { status }
                })
            );
            assert_eq!(opens(&outputs), []);
            assert_eq!(harness.run(StreamInput::TimerFired { token: watchdog }), []);
        }
        for failure in [
            ConnectionFailure::Transport(TransportError::Tls {
                message: "untrusted".into(),
            }),
            ConnectionFailure::Transport(TransportError::Cancelled),
            ConnectionFailure::AuthenticationRequired {
                message: "challenge".into(),
            },
        ] {
            let mut harness = Harness::new();
            harness.run(StreamInput::Start);
            let outputs = harness.finish(Err(failure.clone()));
            assert_eq!(
                last_state(&outputs),
                Some(&ConnectionState::Failed {
                    error: LinkError::Connection(failure)
                })
            );
        }
        // Host contract violations (chunk before head, duplicate head) fail terminally.
        let mut harness = Harness::new();
        harness.run(StreamInput::Start);
        assert!(matches!(
            last_state(&harness.chunk(b"data: early\n\n")),
            Some(ConnectionState::Failed {
                error: LinkError::HostContract { .. }
            })
        ));
    }

    #[test]
    fn healthy_eof_reconnects_immediately_and_unhealthy_backs_off() {
        let mut harness = Harness::new();
        harness.live();
        harness.advance(30_000);
        let outputs = harness.finish(Ok(()));
        assert_eq!(
            last_state(&outputs),
            Some(&ConnectionState::Reconnecting {
                reason: LinkError::EndOfStream,
                failures: 0,
                delay_ms: 0,
            })
        );
        assert_eq!(opens(&outputs), [AttemptId(2)]);
        harness.respond(200, "text/event-stream");
        let resumed = harness.chunk(HEARTBEAT);
        assert!(resumed.contains(&StreamOutput::Ready {
            attempt: AttemptId(2),
            resumed: true
        }));

        // Unhealthy losses ramp across [cap/2, cap) up to 2500ms (with FixedJitter(0)).
        let mut ramp = Harness::new();
        ramp.run(StreamInput::Start);
        let mut delays = Vec::new();
        for _ in 0..7 {
            ramp.respond(200, "text/event-stream");
            ramp.chunk(HEARTBEAT);
            ramp.advance(1_000);
            let out = ramp.finish(Ok(()));
            let (token, delay) = scheduled(&out, TimerKind::Reconnect)[0];
            delays.push(delay);
            ramp.advance(delay);
            ramp.run(StreamInput::TimerFired { token });
        }
        assert_eq!(delays, [125, 250, 500, 1_000, 2_000, 2_500, 2_500]);
        // Restart after terminal failure uses a fresh ramp.
        ramp.respond(401, "text/plain");
        ramp.run(StreamInput::Start);
        assert_eq!(
            scheduled(&ramp.respond(500, "text/plain"), TimerKind::Reconnect)[0].1,
            125
        );
    }

    #[test]
    fn resume_expedites_reconnect_replaces_stale_live_stream_and_starts_stopped() {
        let mut harness = Harness::new();
        let first = harness.live();
        harness.advance(34_999);
        assert_eq!(harness.run(StreamInput::Resume), []);
        harness.advance(1);
        let stale = harness.run(StreamInput::Resume);
        assert!(stale.contains(&StreamOutput::Cancel { attempt: first }));
        assert_eq!(opens(&stale), [AttemptId(2)]);

        harness.accept_and_ready();
        harness.advance(1_000);
        let lost = harness.finish(Err(offline()));
        let (token, _) = scheduled(&lost, TimerKind::Reconnect)[0];
        let expedited = harness.run(StreamInput::Resume);
        assert!(expedited.contains(&StreamOutput::CancelTimer { token }));
        assert_eq!(opens(&expedited), [AttemptId(3)]);
        assert_eq!(harness.run(StreamInput::TimerFired { token }), []);

        harness.run(StreamInput::Stop);
        assert_eq!(opens(&harness.run(StreamInput::Resume)), [AttemptId(4)]);
    }

    #[test]
    fn stall_watchdog_reschedules_on_activity_handles_clock_jump_and_stalls() {
        let mut harness = Harness::new();
        let start = harness.run(StreamInput::Start);
        let first = scheduled(&start, TimerKind::Watchdog)[0].0;
        harness.respond(200, "text/event-stream");
        harness.advance(30_000);
        harness.chunk(HEARTBEAT);
        harness.advance(15_000);
        let rescheduled = harness.run(StreamInput::TimerFired { token: first });
        let (second, remaining) = scheduled(&rescheduled, TimerKind::Watchdog)[0];
        assert_eq!(remaining, 30_000);

        // Backward clock only re-arms without stalling.
        let saved_now = harness.now;
        harness.now = 0;
        let rearmed = harness.run(StreamInput::TimerFired { token: second });
        assert_eq!(last_state(&rearmed), None);
        let (third, _) = scheduled(&rearmed, TimerKind::Watchdog)[0];
        harness.now = saved_now + 30_000;
        let stalled = harness.run(StreamInput::TimerFired { token: third });
        assert_eq!(
            last_state(&stalled),
            Some(&ConnectionState::Reconnecting {
                reason: LinkError::Stalled { silent_ms: 45_000 },
                failures: 0,
                delay_ms: 0,
            })
        );
        assert_eq!(opens(&stalled), [AttemptId(2)]);
    }

    #[test]
    fn bounded_not_found_and_refusal_retries_exhaust_after_ten() {
        for status in [404, 400] {
            let mut harness = Harness::new();
            harness.run(StreamInput::Start);
            for _ in 0..10 {
                let out = harness.respond(status, "application/json");
                let (token, _) = scheduled(&out, TimerKind::Reconnect)[0];
                harness.run(StreamInput::TimerFired { token });
            }
            assert_eq!(
                last_state(&harness.respond(status, "application/json")),
                Some(&ConnectionState::Failed {
                    error: LinkError::HttpStatus { status }
                })
            );
        }
        // Interleaved 503 breaks a refusal streak.
        let mut harness = Harness::new();
        harness.run(StreamInput::Start);
        for round in 0..15 {
            let status = if round == 9 { 503 } else { 400 };
            let out = harness.respond(status, "application/json");
            let (token, _) = scheduled(&out, TimerKind::Reconnect)[0];
            harness.run(StreamInput::TimerFired { token });
        }
        assert!(!is_refusal(503) && !is_refusal(429) && !is_refusal(401));
    }

    #[test]
    fn retryable_content_type_malformed_events_and_framing_errors_reconnect() {
        let mut harness = Harness::new();
        harness.run(StreamInput::Start);
        assert!(matches!(
            last_state(&harness.respond(200, "text/html")),
            Some(ConnectionState::Reconnecting {
                reason: LinkError::UnexpectedContentType { .. },
                ..
            })
        ));

        // Earlier event delivered before malformed frame triggers reconnect; event name fallback works.
        let mut harness = Harness::new();
        harness.run(StreamInput::Start);
        harness.respond(200, "text/event-stream");
        let out = harness.chunk(b"event: session.title\ndata: {\"title\":\"T\"}\n\ndata: {bad\n\n");
        assert_eq!(events(&out).len(), 1);
        assert_eq!(events(&out)[0].event_type, "session.title");
        assert!(matches!(
            last_state(&out),
            Some(ConnectionState::Reconnecting {
                reason: LinkError::MalformedEvent { .. },
                ..
            })
        ));

        // Oversized line hits SseLimits.
        let mut bounded = Harness::with_config(StreamConfig {
            limits: SseLimits {
                max_line_bytes: 64,
                max_event_bytes: 128,
            },
            ..StreamConfig::default()
        });
        bounded.run(StreamInput::Start);
        bounded.respond(200, "text/event-stream");
        assert!(matches!(
            last_state(&bounded.chunk(&[b'x'; 65])),
            Some(ConnectionState::Reconnecting {
                reason: LinkError::Sse(SseError::LineTooLong { .. }),
                ..
            })
        ));
    }

    #[test]
    fn stop_and_hydration_failures_behave_per_contract() {
        let mut harness = Harness::new();
        let start = harness.run(StreamInput::Start);
        let watchdog = scheduled(&start, TimerKind::Watchdog)[0].0;
        let stopped = harness.run(StreamInput::Stop);
        assert_eq!(last_state(&stopped), Some(&ConnectionState::Stopped));
        assert!(stopped.contains(&StreamOutput::CancelTimer { token: watchdog }));
        assert_eq!(harness.run(StreamInput::TimerFired { token: watchdog }), []);

        // Transient hydration failure reopens; 401 hydration stops terminally.
        let mut transient = Harness::new();
        let attempt = transient.live();
        let out = transient.run(StreamInput::HydrationFailed {
            attempt,
            failure: HydrationFailure::Connection(offline()),
        });
        let (token, _) = scheduled(&out, TimerKind::Reconnect)[0];
        assert_eq!(
            opens(&transient.run(StreamInput::TimerFired { token })),
            [AttemptId(2)]
        );

        let mut unauth = Harness::new();
        let attempt = unauth.live();
        let out = unauth.run(StreamInput::HydrationFailed {
            attempt,
            failure: HydrationFailure::HttpStatus { status: 401 },
        });
        assert!(
            matches!(last_state(&out), Some(ConnectionState::Failed { error }) if error.requires_sign_in())
        );
    }

    fn split_at_cuts(bytes: &[u8], cuts: &[usize]) -> Vec<Vec<u8>> {
        let mut points: Vec<usize> = cuts.iter().map(|cut| cut % (bytes.len() + 1)).collect();
        points.extend([0, bytes.len()]);
        points.sort_unstable();
        points.dedup();
        points
            .windows(2)
            .map(|pair| bytes[pair[0]..pair[1]].to_vec())
            .collect()
    }

    proptest! {
        #![proptest_config(ProptestConfig::with_cases(128))]

        /// Any split of the recorded stream yields the same machine outputs, `[DONE]` included.
        #[test]
        fn any_split_yields_the_same_outputs(cuts in prop::collection::vec(any::<usize>(), 0..48)) {
            let mut bytes = recorded_sse_stream("recorded-turn-text-tool-completion.jsonl").bytes;
            bytes.extend_from_slice(b"data: [DONE]\n\n");
            let run = |chunks: &[Vec<u8>]| {
                let mut harness = Harness::new();
                harness.run(StreamInput::Start);
                harness.respond(200, "text/event-stream");
                let mut outputs = Vec::new();
                for chunk in chunks {
                    outputs.extend(harness.run(StreamInput::Chunk {
                        attempt: AttemptId(1),
                        bytes: chunk.clone(),
                    }));
                }
                outputs
            };
            let whole = run(std::slice::from_ref(&bytes));
            prop_assert_eq!(last_state(&whole), Some(&ConnectionState::Closed));
            prop_assert_eq!(run(&split_at_cuts(&bytes, &cuts)), whole);
        }
    }
}
