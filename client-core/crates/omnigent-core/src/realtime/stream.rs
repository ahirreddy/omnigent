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
    use super::{ConnectionState as CS, LinkError as LE, StreamInput as I, StreamOutput as O};
    use crate::http::HttpHeader;
    use crate::realtime::test_support::{FixedJitter, recorded_sse_stream};
    use crate::sse::SseError;

    const HB: &[u8] =
        b"event: session.heartbeat\ndata: {\"type\": \"session.heartbeat\", \"server_time\": null}\n\n";

    struct Harness {
        machine: SessionStream<FixedJitter>,
        now: u64,
    }

    impl Harness {
        fn new() -> Self {
            Self::with(StreamConfig::default())
        }
        fn with(cfg: StreamConfig) -> Self {
            Self {
                machine: SessionStream::new(cfg, FixedJitter(0)),
                now: 1_000,
            }
        }
        fn run(&mut self, input: I) -> Vec<O> {
            self.machine.handle(self.now, input)
        }
        fn id(&self) -> AttemptId {
            self.machine.current_attempt().expect("attempt")
        }
        fn tick(&mut self, token: TimerToken) -> Vec<O> {
            self.run(I::TimerFired { token })
        }
        fn respond(&mut self, status: u16, ct: &str) -> Vec<O> {
            let attempt = self.id();
            let head = StreamResponseHead {
                status,
                headers: vec![HttpHeader::new("Content-Type", ct)],
            };
            self.run(I::Response { attempt, head })
        }
        fn chunk(&mut self, bytes: &[u8]) -> Vec<O> {
            let attempt = self.id();
            self.run(I::Chunk {
                attempt,
                bytes: bytes.to_vec(),
            })
        }
        fn finish(&mut self, result: Result<(), ConnectionFailure>) -> Vec<O> {
            let attempt = self.id();
            self.run(I::Finished { attempt, result })
        }
        fn live(&mut self) -> AttemptId {
            self.run(I::Start);
            assert_eq!(self.respond(200, "text/event-stream; charset=utf-8"), []);
            let attempt = self.id();
            assert!(self.chunk(HB).contains(&O::Ready {
                attempt,
                resumed: attempt.0 > 1
            }));
            attempt
        }
    }

    fn events(out: &[O]) -> Vec<&StreamEvent> {
        out.iter()
            .filter_map(|o| match o {
                O::Event { event, .. } => Some(event),
                _ => None,
            })
            .collect()
    }

    fn timer(out: &[O], kind: TimerKind) -> Option<(TimerToken, u64)> {
        out.iter().find_map(|o| match o {
            O::ScheduleTimer { token, delay_ms } if token.kind == kind => Some((*token, *delay_ms)),
            _ => None,
        })
    }

    fn opens(out: &[O]) -> Vec<AttemptId> {
        out.iter()
            .filter_map(|o| match o {
                O::Open { attempt } => Some(*attempt),
                _ => None,
            })
            .collect()
    }

    fn state(out: &[O]) -> Option<&CS> {
        out.iter().rev().find_map(|o| match o {
            O::StateChanged { state } => Some(state),
            _ => None,
        })
    }

    fn recon(out: &[O]) -> Option<&LE> {
        match state(out) {
            Some(CS::Reconnecting { reason, .. }) => Some(reason),
            _ => None,
        }
    }

    fn failed(out: &[O]) -> Option<&LE> {
        match state(out) {
            Some(CS::Failed { error }) => Some(error),
            _ => None,
        }
    }

    fn offline() -> ConnectionFailure {
        ConnectionFailure::Transport(TransportError::Offline {
            message: "lost".into(),
        })
    }

    #[test]
    fn start_recorded_turn_heartbeats_and_done() {
        let rec = recorded_sse_stream("recorded-turn-text-tool-completion.jsonl");
        let mut h = Harness::new();
        let start = h.run(I::Start);
        assert_eq!(opens(&start), [AttemptId(1)]);
        assert_eq!(timer(&start, TimerKind::Watchdog).unwrap().1, 45_000);
        assert_eq!(h.run(I::Start), []);
        assert_eq!(h.respond(200, "text/event-stream"), []);
        let out = h.chunk(&rec.bytes);
        assert!(out.contains(&O::Ready {
            attempt: AttemptId(1),
            resumed: false
        }));
        let want = rec
            .frames
            .iter()
            .filter(|f| f.event != "session.heartbeat")
            .count();
        assert_eq!(events(&out).len(), want);
        let hb =
            b"event: response.heartbeat\ndata: {\"type\":\"response.heartbeat\"}\n\n: ping\n\n";
        assert_eq!(h.chunk(hb), []);
        let done = h.chunk(
            b"event: session.status\ndata: {\"type\":\"session.status\",\"status\":\"idle\"}\n\n\
              data: [DONE]\n\nevent: session.status\ndata: {\"type\":\"session.status\"}\n\n",
        );
        assert_eq!((events(&done).len(), state(&done)), (1, Some(&CS::Closed)));
        assert_eq!(timer(&done, TimerKind::Reconnect), None);
        assert_eq!(opens(&h.run(I::Start)), [AttemptId(2)]);
    }

    #[test]
    fn terminal_http_tls_auth_and_contract_failures() {
        use ConnectionFailure as CF;
        for status in [302, 401, 403] {
            let mut h = Harness::new();
            let wd = timer(&h.run(I::Start), TimerKind::Watchdog).unwrap().0;
            let o = h.respond(status, "application/json");
            assert_eq!(failed(&o), Some(&LE::HttpStatus { status }));
            assert_eq!((opens(&o), h.tick(wd)), (vec![], vec![]));
        }
        let tls = CF::Transport(TransportError::Tls {
            message: "tls".into(),
        });
        let auth = CF::AuthenticationRequired {
            message: "auth".into(),
        };
        for failure in [tls, CF::Transport(TransportError::Cancelled), auth] {
            let mut h = Harness::new();
            h.run(I::Start);
            let o = h.finish(Err(failure.clone()));
            assert_eq!(failed(&o), Some(&LE::Connection(failure)));
        }
        let mut h = Harness::new();
        h.run(I::Start);
        assert!(matches!(
            failed(&h.chunk(b"data: early\n\n")),
            Some(LE::HostContract { .. })
        ));
    }

    #[test]
    fn eof_backoff_ramp_and_resume_transitions() {
        let mut h = Harness::new();
        h.live();
        h.now += 30_000;
        let out = h.finish(Ok(()));
        let want = CS::Reconnecting {
            reason: LE::EndOfStream,
            failures: 0,
            delay_ms: 0,
        };
        assert_eq!(
            (state(&out), opens(&out)),
            (Some(&want), vec![AttemptId(2)])
        );
        h.respond(200, "text/event-stream");
        assert!(h.chunk(HB).contains(&O::Ready {
            attempt: AttemptId(2),
            resumed: true
        }));

        let mut ramp = Harness::new();
        ramp.run(I::Start);
        let mut delays = Vec::new();
        for _ in 0..7 {
            ramp.respond(200, "text/event-stream");
            ramp.chunk(HB);
            ramp.now += 1_000;
            let (tok, d) = timer(&ramp.finish(Ok(())), TimerKind::Reconnect).unwrap();
            delays.push(d);
            ramp.now += d;
            ramp.tick(tok);
        }
        assert_eq!(delays, [125, 250, 500, 1_000, 2_000, 2_500, 2_500]);
        ramp.respond(401, "text/plain");
        ramp.run(I::Start);
        let r500 = ramp.respond(500, "text/plain");
        assert_eq!(timer(&r500, TimerKind::Reconnect).unwrap().1, 125);

        let mut r = Harness::new();
        let first = r.live();
        r.now += 34_999;
        assert_eq!(r.run(I::Resume), []);
        r.now += 1;
        let stale = r.run(I::Resume);
        assert!(stale.contains(&O::Cancel { attempt: first }));
        assert_eq!(opens(&stale), [AttemptId(2)]);
        assert_eq!(r.respond(200, "text/event-stream"), []);
        r.chunk(HB);
        r.now += 1_000;
        let (tok, _) = timer(&r.finish(Err(offline())), TimerKind::Reconnect).unwrap();
        let exp = r.run(I::Resume);
        assert!(exp.contains(&O::CancelTimer { token: tok }));
        assert_eq!(opens(&exp), [AttemptId(3)]);
        assert_eq!(r.tick(tok), []);
        r.run(I::Stop);
        assert_eq!(opens(&r.run(I::Resume)), [AttemptId(4)]);
    }

    #[test]
    fn watchdog_and_bounded_refusal_retries() {
        let mut h = Harness::new();
        let wd1 = timer(&h.run(I::Start), TimerKind::Watchdog).unwrap().0;
        h.respond(200, "text/event-stream");
        h.now += 30_000;
        h.chunk(HB);
        h.now += 15_000;
        let (wd2, rem) = timer(&h.tick(wd1), TimerKind::Watchdog).unwrap();
        assert_eq!(rem, 30_000);
        let saved = h.now;
        h.now = 0;
        let rearm = h.tick(wd2);
        assert_eq!(state(&rearm), None);
        let (wd3, _) = timer(&rearm, TimerKind::Watchdog).unwrap();
        h.now = saved + 30_000;
        let stalled = h.tick(wd3);
        let want = CS::Reconnecting {
            reason: LE::Stalled { silent_ms: 45_000 },
            failures: 0,
            delay_ms: 0,
        };
        assert_eq!(
            (state(&stalled), opens(&stalled)),
            (Some(&want), vec![AttemptId(2)])
        );

        for status in [404, 400] {
            let mut h = Harness::new();
            h.run(I::Start);
            for _ in 0..10 {
                let (tok, _) =
                    timer(&h.respond(status, "application/json"), TimerKind::Reconnect).unwrap();
                h.tick(tok);
            }
            assert_eq!(
                failed(&h.respond(status, "application/json")),
                Some(&LE::HttpStatus { status })
            );
        }
        let mut streak = Harness::new();
        streak.run(I::Start);
        for i in 0..15 {
            let st = if i == 9 { 503 } else { 400 };
            let (tok, _) = timer(
                &streak.respond(st, "application/json"),
                TimerKind::Reconnect,
            )
            .unwrap();
            streak.tick(tok);
        }
        assert!(!is_refusal(503) && !is_refusal(429) && !is_refusal(401));
    }

    #[test]
    fn retryable_framing_stop_and_hydration_failures() {
        let mut h = Harness::new();
        h.run(I::Start);
        assert!(matches!(
            recon(&h.respond(200, "text/html")),
            Some(LE::UnexpectedContentType { .. })
        ));
        let mut bad = Harness::new();
        bad.run(I::Start);
        bad.respond(200, "text/event-stream");
        let o = bad.chunk(b"event: session.title\ndata: {\"title\":\"T\"}\n\ndata: {bad\n\n");
        assert_eq!(
            (events(&o).len(), events(&o)[0].event_type.as_str()),
            (1, "session.title")
        );
        assert!(matches!(recon(&o), Some(LE::MalformedEvent { .. })));
        let limits = SseLimits {
            max_line_bytes: 64,
            max_event_bytes: 128,
        };
        let mut lim = Harness::with(StreamConfig {
            limits,
            ..StreamConfig::default()
        });
        lim.run(I::Start);
        lim.respond(200, "text/event-stream");
        assert!(matches!(
            recon(&lim.chunk(&[b'x'; 65])),
            Some(LE::Sse(SseError::LineTooLong { .. }))
        ));

        let mut stop = Harness::new();
        let wd = timer(&stop.run(I::Start), TimerKind::Watchdog).unwrap().0;
        let stopped = stop.run(I::Stop);
        assert_eq!(state(&stopped), Some(&CS::Stopped));
        assert!(stopped.contains(&O::CancelTimer { token: wd }));
        assert_eq!(stop.tick(wd), []);

        let mut tr = Harness::new();
        let attempt = tr.live();
        let hf = I::HydrationFailed {
            attempt,
            failure: HydrationFailure::Connection(offline()),
        };
        let (tok, _) = timer(&tr.run(hf), TimerKind::Reconnect).unwrap();
        assert_eq!(opens(&tr.tick(tok)), [AttemptId(2)]);
        let mut un = Harness::new();
        let attempt = un.live();
        let hf = I::HydrationFailed {
            attempt,
            failure: HydrationFailure::HttpStatus { status: 401 },
        };
        assert!(failed(&un.run(hf)).is_some_and(LE::requires_sign_in));
    }

    proptest! {
        #![proptest_config(ProptestConfig::with_cases(128))]

        #[test]
        fn any_split_yields_the_same_outputs(cuts in prop::collection::vec(any::<usize>(), 0..48)) {
            let mut bytes = recorded_sse_stream("recorded-turn-text-tool-completion.jsonl").bytes;
            bytes.extend_from_slice(b"data: [DONE]\n\n");
            let mut pts: Vec<usize> = cuts.iter().map(|c| c % (bytes.len() + 1)).collect();
            pts.extend([0, bytes.len()]);
            pts.sort_unstable();
            pts.dedup();
            let chunks: Vec<Vec<u8>> = pts.windows(2).map(|p| bytes[p[0]..p[1]].to_vec()).collect();
            let run = |parts: &[Vec<u8>]| -> Vec<O> {
                let mut h = Harness::new();
                h.run(I::Start);
                h.respond(200, "text/event-stream");
                parts.iter().flat_map(|b| h.chunk(b)).collect()
            };
            let whole = run(std::slice::from_ref(&bytes));
            prop_assert_eq!(state(&whole), Some(&CS::Closed));
            prop_assert_eq!(run(&chunks), whole);
        }
    }
}
