//! `GET /v1/sessions/{id}/stream` connection state machine.

use serde_json::{Map, Value};

use super::backoff::{JitterSource, Retry, RetryConfig, RetryDecision};
use super::host::{ConnectionFailure, StreamResponseHead};
use super::link::{
    AttemptId, ConnectionState, HydrationFailure, Ids, LinkError, TimerKind, TimerToken,
};
use crate::http::TransportError;
use crate::macros::{pub_enums, pub_structs};
use crate::sse::{SseEvent, SseLimits, SseParser};

/// Event types that only prove the stream is alive.
pub const HEARTBEAT_EVENT_TYPES: [&str; 2] = ["session.heartbeat", "response.heartbeat"];

pub_structs! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq)] pub struct StreamConfig => "Tunables for [`SessionStream`]." {
        pub retry: RetryConfig => "Reconnect policy.",
        pub stall_timeout_ms: u64 => "Silence, in ms, after which the stream is declared stalled.",
        pub limits: SseLimits => "SSE line and event caps.",
        pub max_refused_retries: u32 => "Consecutive refusals of the request itself (a 4xx waiting cannot change, such as 400) retried before the stream fails.",
        pub stale_after_ms: u64 => "Silence, in ms, after which [`StreamInput::Resume`] replaces a live stream: it may have died while the device slept.",
    }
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

/// Whether `status` refuses the request itself: a client error other than the ones with their own rule (401 and 403 fail at once, 404 has its own run) or that ask to try later (408, 425, 429).
#[must_use]
pub const fn is_refusal(status: u16) -> bool {
    matches!(status, 400..=499) && !matches!(status, 401 | 403 | 404 | 408 | 425 | 429)
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct StreamEvent => "One decoded stream event." {
        pub event_type: String => "The event type, for example `response.output_text.delta`.",
        pub data: Map<String, Value> => "The full payload, including `type`.",
    }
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
    /// # Errors
    /// Returns a description when `data` is not a JSON object, when its `type` is not a string, or when the frame has neither a `type` nor an `event:` name.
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

pub_enums! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub enum StreamInput => "Inputs to [`SessionStream::handle`]." {
        Start => "Start (or restart after `Stopped`, `Closed` or `Failed`) with a fresh backoff ramp.",
        Resume => "The app is back (foreground, wake, network restored): what ended starts as with [`Self::Start`], a pending reconnect is made now, and a live stream silent for [`StreamConfig::stale_after_ms`] is replaced.",
        Stop => "Stop and cancel everything.",
        OpenFailed { attempt: AttemptId => "The attempt it was opening.", error: TransportError => "The host's error." } => "[`super::EventStreamTransport::open`] resolved `Err`.",
        Response { attempt: AttemptId => "The attempt the sink belongs to.", head: StreamResponseHead => "Status and headers." } => "[`super::ByteSink::response`].",
        Chunk { attempt: AttemptId => "The attempt the sink belongs to.", bytes: Vec<u8> => "Body bytes." } => "[`super::ByteSink::chunk`].",
        Finished { attempt: AttemptId => "The attempt the sink belongs to.", result: Result<(), ConnectionFailure> => "EOF or the failure." } => "[`super::ByteSink::finish`].",
        HydrationFailed { attempt: AttemptId => "The attempt whose [`StreamOutput::Ready`] started the hydration.", failure: HydrationFailure => "What went wrong." } => "The hydration handoff for this attempt failed.",
        TimerFired { token: TimerToken => "Its token." } => "A timer scheduled with [`StreamOutput::ScheduleTimer`] fired.",
    }
    #[derive(Debug, Clone, PartialEq, Eq)] pub enum StreamOutput => "Work for the driver, returned by [`SessionStream::handle`] in execution order." {
        Open { attempt: AttemptId => "The new attempt." } => "Build the stream request (with fresh credentials) and open it with a sink for `attempt`.",
        Cancel { attempt: AttemptId => "The attempt to cancel." } => "Cancel the stream opened for `attempt`.",
        ScheduleTimer { token: TimerToken => "The token to deliver.", delay_ms: u64 => "The delay from the current `now_ms`." } => "Deliver [`StreamInput::TimerFired`] with `token` after `delay_ms`.",
        CancelTimer { token: TimerToken => "Its token." } => "The timer `token` is no longer needed.",
        StateChanged { state: ConnectionState => "The new state." } => "The public connection state changed.",
        Ready { attempt: AttemptId => "The live attempt.", resumed: bool => "An earlier attempt of this machine was live, so events may have been missed and history must be reconciled (contract §5.2)." } => "The attempt is live: the server registered the subscriber.",
        Event { attempt: AttemptId => "The attempt it arrived on.", event: StreamEvent => "The event." } => "A stream event, in arrival order.",
    }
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

/// Pure state machine for one session's SSE stream.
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
    refusals: u32,
}

impl<J: JitterSource> SessionStream<J> {
    /// An idle machine.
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

    /// Applies one input at `now_ms` (from the host [`super::Clock`]) and returns the work it causes, in order.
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
    use super::*;
    use super::{ConnectionState as CS, LinkError as LE, StreamInput as I, StreamOutput as O};
    use crate::http::HttpHeader;
    use crate::realtime::test_support::{FixedJitter, recorded_sse_stream};
    use crate::sse::SseError;
    use crate::testing::{chk, eqs};
    use proptest::prelude::*;
    const HB: &[u8] = b"event: session.heartbeat\ndata: {\"type\": \"session.heartbeat\", \"server_time\": null}\n\n";
    struct H(SessionStream<FixedJitter>, u64);
    impl H {
        fn new() -> Self {
            Self::with(StreamConfig::default())
        }
        fn with(cfg: StreamConfig) -> Self {
            Self(SessionStream::new(cfg, FixedJitter(0)), 1_000)
        }
        fn run(&mut self, i: I) -> Vec<O> {
            self.0.handle(self.1, i)
        }
        fn id(&self) -> AttemptId {
            self.0.current_attempt().expect("attempt")
        }
        fn tick(&mut self, token: TimerToken) -> Vec<O> {
            self.run(I::TimerFired { token })
        }
        fn respond(&mut self, status: u16, ct: &str) -> Vec<O> {
            let attempt = self.id();
            self.run(I::Response {
                attempt,
                head: StreamResponseHead {
                    status,
                    headers: vec![HttpHeader::new("Content-Type", ct)],
                },
            })
        }
        fn chunk(&mut self, b: &[u8]) -> Vec<O> {
            let attempt = self.id();
            self.run(I::Chunk {
                attempt,
                bytes: b.to_vec(),
            })
        }
        fn finish(&mut self, result: Result<(), ConnectionFailure>) -> Vec<O> {
            let attempt = self.id();
            self.run(I::Finished { attempt, result })
        }
        fn open_sse(&mut self) {
            self.run(I::Start);
            self.respond(200, "text/event-stream");
        }
        fn live(&mut self) -> AttemptId {
            self.open_sse();
            let attempt = self.id();
            assert!(self.chunk(HB).contains(&O::Ready {
                attempt,
                resumed: attempt.0 > 1
            }));
            attempt
        }
    }
    fn events(o: &[O]) -> usize {
        o.iter().filter(|x| matches!(x, O::Event { .. })).count()
    }
    fn timer(o: &[O], k: TimerKind) -> Option<(TimerToken, u64)> {
        o.iter().find_map(|x| match x {
            O::ScheduleTimer { token, delay_ms } if token.kind == k => Some((*token, *delay_ms)),
            _ => None,
        })
    }
    fn opens(o: &[O]) -> Vec<AttemptId> {
        o.iter()
            .filter_map(|x| match x {
                O::Open { attempt } => Some(*attempt),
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
    fn offline() -> ConnectionFailure {
        ConnectionFailure::Transport(TransportError::Offline {
            message: "lost".into(),
        })
    }

    #[test]
    fn lifecycle_done_and_terminal_failures() {
        let rec = recorded_sse_stream("recorded-turn-text-tool-completion.jsonl");
        let mut h = H::new();
        let start = h.run(I::Start);
        assert!(h.run(I::Start).is_empty() && h.respond(200, "text/event-stream").is_empty());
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
        assert_eq!(
            h.chunk(
                b"event: response.heartbeat\ndata: {\"type\":\"response.heartbeat\"}\n\n: ping\n\n"
            )
            .len(),
            0
        );
        let done = h.chunk(b"event: session.status\ndata: {\"type\":\"session.status\",\"status\":\"idle\"}\n\ndata: [DONE]\n\nevent: session.status\ndata: {\"type\":\"session.status\"}\n\n");
        let mut f = H::new();
        let wd = timer(&f.run(I::Start), TimerKind::Watchdog).unwrap().0;
        let o = f.respond(401, "application/json");
        assert!(opens(&o).is_empty() && f.tick(wd).is_empty());
        let mut c = H::new();
        c.run(I::Start);
        eqs! {
            (opens(&start), timer(&start, TimerKind::Watchdog).unwrap().1) => (vec![AttemptId(1)], 45_000);
            (events(&out), events(&done), state(&done), timer(&done, TimerKind::Reconnect)) => (want, 1, Some(&CS::Closed), None);
            (opens(&h.run(I::Start)), failed(&o)) => (vec![AttemptId(2)], Some(&LE::HttpStatus { status: 401 }));
        }
        chk! { failed(&c.chunk(b"data: early\n\n")) => Some(LE::HostContract { .. }); }
    }

    #[test]
    fn backoff_and_resume() {
        let mut e = H::new();
        e.live();
        e.1 += 30_000;
        let eo = e.finish(Ok(()));
        e.respond(200, "text/event-stream");
        assert!(e.chunk(HB).contains(&O::Ready {
            attempt: AttemptId(2),
            resumed: true
        }));
        let mut ramp = H::new();
        ramp.run(I::Start);
        let delays: Vec<_> = (0..7)
            .map(|_| {
                ramp.respond(200, "text/event-stream");
                ramp.chunk(HB);
                ramp.1 += 1_000;
                let (tok, d) = timer(&ramp.finish(Ok(())), TimerKind::Reconnect).unwrap();
                ramp.1 += d;
                ramp.tick(tok);
                d
            })
            .collect();
        ramp.respond(401, "text/plain");
        ramp.run(I::Start);
        let first_retry = timer(&ramp.respond(500, "text/plain"), TimerKind::Reconnect)
            .unwrap()
            .1;
        let mut r = H::new();
        let first = r.live();
        r.1 += 34_999;
        assert_eq!(r.run(I::Resume).len(), 0);
        r.1 += 1;
        let stale = r.run(I::Resume);
        assert!(stale.contains(&O::Cancel { attempt: first }) && opens(&stale) == [AttemptId(2)]);
        r.respond(200, "text/event-stream");
        r.chunk(HB);
        r.1 += 1_000;
        let (tok, _) = timer(&r.finish(Err(offline())), TimerKind::Reconnect).unwrap();
        let exp = r.run(I::Resume);
        assert!(
            exp.contains(&O::CancelTimer { token: tok })
                && opens(&exp) == [AttemptId(3)]
                && r.tick(tok).is_empty()
        );
        r.run(I::Stop);
        eqs! {
            (opens(&eo), reconn(&eo)) => (vec![AttemptId(2)], Some(&LE::EndOfStream));
            (delays, first_retry, opens(&r.run(I::Resume))) => (vec![125, 250, 500, 1_000, 2_000, 2_500, 2_500], 125, vec![AttemptId(4)]);
        }
    }

    #[test]
    fn watchdog_refusal_framing_stop_and_hydration() {
        let mut w = H::new();
        let wd1 = timer(&w.run(I::Start), TimerKind::Watchdog).unwrap().0;
        w.respond(200, "text/event-stream");
        w.1 += 30_000;
        w.chunk(HB);
        w.1 += 15_000;
        let (wd2, rem) = timer(&w.tick(wd1), TimerKind::Watchdog).unwrap();
        let saved = w.1;
        w.1 = 0;
        let (wd3, _) = timer(&w.tick(wd2), TimerKind::Watchdog).unwrap();
        w.1 = saved + 30_000;
        let st = w.tick(wd3);
        for status in [404, 400] {
            let mut m = H::new();
            m.run(I::Start);
            for _ in 0..10 {
                let (tok, _) =
                    timer(&m.respond(status, "application/json"), TimerKind::Reconnect).unwrap();
                m.tick(tok);
            }
            assert_eq!(
                failed(&m.respond(status, "application/json")),
                Some(&LE::HttpStatus { status })
            );
        }
        let mut s = H::new();
        s.run(I::Start);
        for i in 0..15 {
            let (tok, _) = timer(
                &s.respond(if i == 9 { 503 } else { 400 }, "application/json"),
                TimerKind::Reconnect,
            )
            .unwrap();
            s.tick(tok);
        }
        eqs! { (rem, opens(&st), reconn(&st)) => (30_000, vec![AttemptId(2)], Some(&LE::Stalled { silent_ms: 45_000 })); }
    }

    #[test]
    fn framing_stop_and_hydration() {
        let mut ct = H::new();
        ct.run(I::Start);
        let mut bad = H::new();
        bad.open_sse();
        let bo = bad.chunk(b"event: session.title\ndata: {\"title\":\"T\"}\n\ndata: {bad\n\n");
        let mut lim = H::with(StreamConfig {
            limits: SseLimits {
                max_line_bytes: 64,
                max_event_bytes: 128,
            },
            ..StreamConfig::default()
        });
        lim.open_sse();
        let mut stp = H::new();
        let wd = timer(&stp.run(I::Start), TimerKind::Watchdog).unwrap().0;
        let stopped = stp.run(I::Stop);
        assert!(stopped.contains(&O::CancelTimer { token: wd }) && stp.tick(wd).is_empty());
        let mut tr = H::new();
        let a = tr.live();
        let (tok, _) = timer(
            &tr.run(I::HydrationFailed {
                attempt: a,
                failure: HydrationFailure::Connection(offline()),
            }),
            TimerKind::Reconnect,
        )
        .unwrap();
        let mut un = H::new();
        let a2 = un.live();
        assert!(
            failed(&un.run(I::HydrationFailed {
                attempt: a2,
                failure: HydrationFailure::HttpStatus { status: 401 }
            }))
            .is_some_and(LE::requires_sign_in)
        );
        eqs! { (events(&bo), state(&stopped), opens(&tr.tick(tok))) => (1, Some(&CS::Stopped), vec![AttemptId(2)]); }
        chk! {
            reconn(&ct.respond(200, "text/html")) => Some(LE::UnexpectedContentType { .. });
            reconn(&bo) => Some(LE::MalformedEvent { .. });
            reconn(&lim.chunk(&[b'x'; 65])) => Some(LE::Sse(SseError::LineTooLong { .. }));
        }
    }
    proptest! {
        #![proptest_config(ProptestConfig::with_cases(128))]
        #[test]
        fn any_split_yields_the_same_outputs(cuts in prop::collection::vec(any::<usize>(), 0..48)) {
            let mut bytes = recorded_sse_stream("recorded-turn-text-tool-completion.jsonl").bytes;
            bytes.extend_from_slice(b"data: [DONE]\n\n");
            let mut pts: Vec<usize> = cuts.iter().map(|c| c % (bytes.len() + 1)).collect();
            pts.extend([0, bytes.len()]); pts.sort_unstable(); pts.dedup();
            let chunks: Vec<Vec<u8>> = pts.windows(2).map(|p| bytes[p[0]..p[1]].to_vec()).collect();
            let run = |parts: &[Vec<u8>]| -> Vec<O> {
                let mut h = H::new(); h.open_sse();
                parts.iter().flat_map(|b| h.chunk(b)).collect()
            };
            let whole = run(std::slice::from_ref(&bytes));
            prop_assert_eq!(state(&whole), Some(&CS::Closed));
            prop_assert_eq!(run(&chunks), whole);
        }
    }
}
