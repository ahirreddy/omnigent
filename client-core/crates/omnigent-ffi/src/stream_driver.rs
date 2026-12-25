//! Per-session stream driver and older-history pagination.

use std::collections::HashMap;
use std::sync::Arc;

use futures::future::AbortHandle;
use omnigent_core as core;
use omnigent_core::SessionError;
use omnigent_core::items::{ConversationPage, HistoryPage};
use omnigent_core::realtime::{
    AttemptId, ConnectionFailure, ConnectionState, HydrationFailure, SessionStream, SplitMix64,
    StreamConfig, StreamInput, StreamOutput,
};
use omnigent_core::reconcile::{
    ConversationSync, HistoryPaging, HydrationRequest, OlderHistoryRequest, SyncError, SyncUpdate,
};
use omnigent_core::reducer;
use omnigent_core::sessions::OLDER_HISTORY_PAGE_LIMIT;

use crate::decisions::DecisionCard;
use crate::engine::{Engine, Msg};
use crate::errors::{CoreError, core_error};
use crate::events::CoreEvent;
use crate::host::{ByteSink, SinkEvent, StreamHandle};
use crate::macros::map_vec;
use crate::remote_browser::BrowserActionRequest;
use crate::runtime::{abort_opt, post};
use crate::terminal::TerminalView;
use crate::transcript::TranscriptChange;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct DriverInstance(u64);

pub(crate) struct Applied {
    pub(crate) change: Option<TranscriptChange>,
    pub(crate) decisions: Option<Vec<DecisionCard>>,
    pub(crate) effects: reducer::Effects,
    pub(crate) hydrate: Option<HydrationRequest>,
    pub(crate) revision: u64,
}

impl Applied {
    fn new(update: SyncUpdate, session_id: &str) -> Self {
        Self {
            change: TranscriptChange::from_changes(&update.changes),
            decisions: update.changes.decisions.as_ref().map(|items| {
                items
                    .iter()
                    .map(|d| DecisionCard::from_reducer(d, session_id))
                    .collect()
            }),
            effects: update.effects,
            hydrate: update.hydrate,
            revision: update.revision,
        }
    }
}

enum PageAhead {
    Fetching {
        request: OlderHistoryRequest,
        publish: bool,
    },
    Ready {
        request: OlderHistoryRequest,
        page: HistoryPage,
    },
}

pub(crate) type HistoryLoaded = (
    String,
    DriverInstance,
    OlderHistoryRequest,
    Result<HistoryPage, SessionError>,
);

pub(crate) enum HistoryMsg {
    Load(String),
    Loaded(Box<HistoryLoaded>),
}

pub(crate) struct SessionDriver {
    pub(crate) instance: DriverInstance,
    pub(crate) session_id: String,
    pub(crate) sync: ConversationSync,
    machine: Option<SessionStream<SplitMix64>>,
    pub(crate) handles: HashMap<AttemptId, Arc<dyn StreamHandle>>,
    pub(crate) timers: HashMap<u64, AbortHandle>,
    live_attempt: Option<AttemptId>,
    revision: u64,
    pub(crate) terminals: core::terminal::TerminalInventory,
    pub(crate) terminal_view: Option<TerminalView>,
    pub(crate) terminal_tick: Option<AbortHandle>,
    stream_keyed: bool,
    pub(crate) paging: Option<HistoryPaging>,
    history_ahead: Option<PageAhead>,
    pub(crate) saved: crate::cache_driver::DriverSaved,
}

impl SessionDriver {
    pub(crate) fn apply(&mut self, f: impl FnOnce(&mut ConversationSync) -> SyncUpdate) -> Applied {
        Applied::new(f(&mut self.sync), &self.session_id)
    }

    pub(crate) fn try_apply<E: Into<SyncError>>(
        &mut self,
        f: impl FnOnce(&mut ConversationSync) -> Result<SyncUpdate, E>,
    ) -> Result<Applied, CoreError> {
        let update = f(&mut self.sync).map_err(|e| core_error(e.into()))?;
        Ok(Applied::new(update, &self.session_id))
    }

    fn row_count(&self) -> usize {
        self.sync
            .published()
            .map_or(0, |p| p.transcript_rows().count())
    }
}

fn hydration_failure(error: &SessionError) -> HydrationFailure {
    use core::http::TransportError;
    match error {
        SessionError::Unauthorized { .. } => HydrationFailure::HttpStatus { status: 401 },
        SessionError::Forbidden => HydrationFailure::HttpStatus { status: 403 },
        SessionError::SessionNotFound { .. } => HydrationFailure::HttpStatus { status: 404 },
        SessionError::HttpStatus { status } | SessionError::RedirectNotAllowed { status } => {
            HydrationFailure::HttpStatus { status: *status }
        }
        SessionError::Transport(e) => {
            HydrationFailure::Connection(ConnectionFailure::Transport(e.clone()))
        }
        SessionError::Cancelled | SessionError::NotConnected => {
            HydrationFailure::Connection(ConnectionFailure::Transport(TransportError::Cancelled))
        }
        other => HydrationFailure::Malformed {
            message: other.to_string(),
        },
    }
}

impl Engine {
    pub(crate) fn open_session(&mut self, session_id: &str) {
        if !self.drivers.contains_key(session_id) {
            let machine = (!self.is_demo()).then(|| {
                SessionStream::new(StreamConfig::default(), Self::seeded(&mut self.jitter))
            });
            let instance = DriverInstance(self.next_driver);
            self.next_driver += 1;
            self.sessions.clear_stream_log(session_id);
            self.drivers.insert(
                session_id.to_owned(),
                SessionDriver {
                    instance,
                    session_id: session_id.to_owned(),
                    sync: ConversationSync::new(session_id),
                    machine,
                    handles: HashMap::new(),
                    timers: HashMap::new(),
                    live_attempt: None,
                    revision: 0,
                    terminals: core::terminal::TerminalInventory::new(session_id),
                    terminal_view: None,
                    terminal_tick: None,
                    stream_keyed: false,
                    paging: None,
                    history_ahead: None,
                    saved: crate::cache_driver::DriverSaved::default(),
                },
            );
            if let Some(applied) = self.restore_saved(session_id)
                && let Some(driver) = self.drivers.get_mut(session_id)
            {
                driver.revision = applied.revision;
            }
        }
        if let Some(driver) = self.drivers.get_mut(session_id) {
            driver.paging = None;
            driver.saved.offline_reported = false;
        }
        self.emit_transcript_reset(session_id);
        self.emit_paging(session_id);
        self.report_session_offline(session_id);
        if !self.is_connected() {
            return;
        }
        if self.is_demo() {
            if let Some(request) = self
                .drivers
                .get_mut(session_id)
                .map(|d| d.sync.open_stream())
            {
                self.spawn_hydration(session_id, None, request);
                self.demo_link(session_id, ConnectionState::Live);
            }
        } else {
            self.stream_input(session_id, StreamInput::Start);
        }
    }

    pub(crate) fn demo_link(&self, session_id: &str, state: ConnectionState) {
        self.emit(CoreEvent::SessionLinkChanged {
            session_id: session_id.to_owned(),
            state: state.into(),
        });
    }

    pub(crate) fn emit_transcript_reset(&self, session_id: &str) {
        let Some(d) = self.drivers.get(session_id) else {
            return;
        };
        let pub_state = d.sync.published();
        self.emit(CoreEvent::TranscriptReset {
            session_id: session_id.to_owned(),
            revision: d.revision,
            rows: pub_state
                .map(|p| map_vec(p.rows.clone()))
                .unwrap_or_default(),
            header: d.sync.shown_header().map(Into::into),
            sections: d
                .sync
                .reducer()
                .map(|r| r.sections().to_vec())
                .unwrap_or_default(),
            decisions: pub_state
                .map(|p| {
                    p.decisions
                        .iter()
                        .map(|c| DecisionCard::from_reducer(c, session_id))
                        .collect()
                })
                .unwrap_or_default(),
        });
    }

    pub(crate) fn close_session(&mut self, session_id: &str) {
        self.save_pending(session_id);
        self.stream_input(session_id, StreamInput::Stop);
        let Some(mut driver) = self.drivers.remove(session_id) else {
            return;
        };
        for timer in driver.timers.values() {
            timer.abort();
        }
        abort_opt(&mut driver.terminal_tick);
        for handle in driver.handles.values() {
            handle.cancel();
        }
        driver.sync.stop();
        self.sessions.set_live_session(session_id, false);
        self.sessions.clear_stream_log(session_id);
    }

    pub(crate) fn is_current_driver(&self, session_id: &str, instance: DriverInstance) -> bool {
        self.drivers
            .get(session_id)
            .is_some_and(|d| d.instance == instance)
    }

    pub(crate) fn stream_message(
        &mut self,
        session_id: &str,
        driver: DriverInstance,
        input: StreamInput,
    ) {
        if self.is_current_driver(session_id, driver) {
            self.stream_input(session_id, input);
        }
    }

    pub(crate) fn stream_input(&mut self, session_id: &str, input: StreamInput) {
        let now = self.host.now_ms();
        if let StreamInput::Response { head, .. } = &input
            && head.status == 400
        {
            let keyed = self.drivers.get(session_id).is_some_and(|d| d.stream_keyed);
            self.sessions
                .stream_refused(&format!("/v1/sessions/{session_id}/stream"), keyed);
        }
        let Some(driver) = self.drivers.get_mut(session_id) else {
            return;
        };
        match &input {
            StreamInput::Finished { attempt, .. } => {
                driver.handles.remove(attempt);
            }
            StreamInput::TimerFired { token } => {
                driver.timers.remove(&token.id);
            }
            _ => {}
        }
        let Some(machine) = driver.machine.as_mut() else {
            return;
        };
        for output in machine.handle(now, input) {
            self.stream_output(session_id, output);
        }
    }

    fn stream_output(&mut self, session_id: &str, output: StreamOutput) {
        match output {
            StreamOutput::Open { attempt } => self.open_stream(session_id, attempt),
            StreamOutput::Cancel { attempt } => {
                if let Some(h) = self
                    .drivers
                    .get_mut(session_id)
                    .and_then(|d| d.handles.remove(&attempt))
                {
                    h.cancel();
                }
            }
            StreamOutput::ScheduleTimer { token, delay_ms } => {
                let Some(driver) = self.drivers.get(session_id).map(|d| d.instance) else {
                    return;
                };
                let timer = self.host.post_after(
                    delay_ms,
                    &self.tx,
                    Msg::Stream(
                        session_id.to_owned(),
                        driver,
                        StreamInput::TimerFired { token },
                    ),
                );
                if let Some(d) = self.drivers.get_mut(session_id) {
                    d.timers.insert(token.id, timer);
                }
            }
            StreamOutput::CancelTimer { token } => {
                if let Some(t) = self
                    .drivers
                    .get_mut(session_id)
                    .and_then(|d| d.timers.remove(&token.id))
                {
                    t.abort();
                }
            }
            StreamOutput::StateChanged { state } => self.stream_state(session_id, state),
            StreamOutput::Ready { attempt, .. } => {
                let Some(driver) = self.drivers.get_mut(session_id) else {
                    return;
                };
                driver.live_attempt = Some(attempt);
                let request = driver.sync.open_stream();
                self.spawn_hydration(session_id, Some(attempt), request);
            }
            StreamOutput::Event { attempt, event } => self.stream_event(session_id, attempt, event),
        }
    }

    fn open_stream(&mut self, session_id: &str, attempt: AttemptId) {
        let Some(driver) = self.drivers.get(session_id).map(|d| d.instance) else {
            return;
        };
        if !self.sessions.stream_needs_host(session_id) {
            self.open_routed_stream(session_id, attempt);
            return;
        }
        let id = session_id.to_owned();
        self.spawn_msg(move |sessions| async move {
            sessions.resolve_session_host(&id).await;
            Msg::StreamRouted(id, driver, attempt)
        });
    }

    pub(crate) fn stream_routed(
        &mut self,
        session_id: &str,
        instance: DriverInstance,
        attempt: AttemptId,
    ) {
        let current = self
            .drivers
            .get(session_id)
            .filter(|d| d.instance == instance)
            .and_then(|d| d.machine.as_ref())
            .and_then(SessionStream::current_attempt);
        if current == Some(attempt) {
            self.open_routed_stream(session_id, attempt);
        }
    }

    fn open_routed_stream(&mut self, session_id: &str, attempt: AttemptId) {
        let (Some(link), Some(streams)) = (self.link.clone(), self.transports.streams.clone())
        else {
            return;
        };
        let path = format!("/v1/sessions/{session_id}/stream");
        let slice_key = self.sessions.slice_key(&path);
        let Some(driver) = self.drivers.get_mut(session_id) else {
            return;
        };
        driver.stream_keyed = slice_key.is_some();
        let instance = driver.instance;
        let request = match link.endpoint.request_with(
            "GET",
            &path,
            &[],
            "text/event-stream",
            link.bearer.as_ref(),
        ) {
            Ok(mut req) => {
                if let Some(key) = slice_key {
                    req.headers
                        .push(core::http::HttpHeader::new(core::SLICE_KEY_HEADER, key));
                }
                req
            }
            Err(error) => {
                let message = error.to_string();
                self.session_error(session_id, error.into());
                self.stream_input(
                    session_id,
                    StreamInput::OpenFailed {
                        attempt,
                        error: core::http::TransportError::Other { message },
                    },
                );
                return;
            }
        };
        let (tx, id) = (self.sender(), session_id.to_owned());
        let sink = ByteSink::new(move |event| {
            let input = match event {
                SinkEvent::Response(head) => StreamInput::Response { attempt, head },
                SinkEvent::Chunk(bytes) => StreamInput::Chunk { attempt, bytes },
                SinkEvent::Finished(result) => StreamInput::Finished { attempt, result },
            };
            post(&tx, Msg::Stream(id.clone(), instance, input));
        });
        match streams.open_stream(request, sink) {
            Ok(handle) => {
                if let Some(driver) = self.drivers.get_mut(session_id) {
                    driver.handles.insert(attempt, handle);
                } else {
                    handle.cancel();
                }
            }
            Err(error) => self.stream_input(session_id, StreamInput::OpenFailed { attempt, error }),
        }
    }

    fn stream_state(&mut self, session_id: &str, state: ConnectionState) {
        if !matches!(state, ConnectionState::Live | ConnectionState::Connecting) {
            if let Some(driver) = self.drivers.get_mut(session_id) {
                driver.live_attempt = None;
                driver.sync.close_stream();
            }
            self.sessions.set_live_session(session_id, false);
        }
        let sign_in = match &state {
            ConnectionState::Failed { error } if error.requires_sign_in() => {
                Some(CoreError::from(error.clone()))
            }
            _ => None,
        };
        self.saved_link(session_id, &state);
        self.emit(CoreEvent::SessionLinkChanged {
            session_id: session_id.to_owned(),
            state: state.into(),
        });
        if let Some(reason) = sign_in {
            self.sign_in_lost(reason);
        }
    }

    fn stream_event(
        &mut self,
        session_id: &str,
        attempt: AttemptId,
        event: core::realtime::StreamEvent,
    ) {
        if !self.drivers.contains_key(session_id) {
            return;
        }
        let value = event.into_value();
        self.sessions
            .record_stream_log(session_id, &value, self.host.now_ms());
        let decoded = reducer::decode_event(value.clone(), session_id);
        if let Ok(Some(decoded)) = &decoded {
            self.sessions.record_stream_event(session_id, decoded);
        }
        let Some(driver) = self.drivers.get_mut(session_id) else {
            return;
        };
        let applied = driver
            .sync
            .handle_event(value)
            .map(|u| Applied::new(u, session_id));
        if let Ok(Some(decoded)) = &decoded {
            self.terminal_event(session_id, decoded);
            if applied.is_ok() {
                self.saved_streamed(session_id, decoded);
            }
        }
        match applied {
            Ok(applied) => self.publish(session_id, applied),
            Err(SyncError::BufferOverflow { limit }) => {
                if let Some(driver) = self.drivers.get_mut(session_id) {
                    driver.sync.close_stream();
                }
                self.stream_input(
                    session_id,
                    StreamInput::HydrationFailed {
                        attempt,
                        failure: HydrationFailure::Connection(ConnectionFailure::Transport(
                            core::http::TransportError::Other {
                                message: format!(
                                    "more than {limit} events arrived while history loaded"
                                ),
                            },
                        )),
                    },
                );
            }
            Err(error) => self.session_error(session_id, core_error(error)),
        }
    }

    pub(crate) fn expect_turn(&mut self, session_id: &str, expectation: u64) {
        let Some(driver) = self.drivers.get_mut(session_id) else {
            return;
        };
        let applied = driver.apply(|s| s.expect_turn(expectation));
        self.publish(session_id, applied);
        let ended = core::ClientEvent::TurnExpectationEnded {
            session_id: session_id.to_owned(),
            expectation,
        };
        drop(self.host.post_after(
            core::reconcile::TURN_EXPECTATION_MS,
            &self.tx,
            Msg::Client(ended),
        ));
    }

    pub(crate) fn end_turn_expectation(&mut self, session_id: &str, expectation: u64) {
        if let Some(driver) = self.drivers.get_mut(session_id) {
            let applied = driver.apply(|s| s.end_turn_expectation(expectation));
            self.publish(session_id, applied);
        }
    }

    pub(crate) fn request_hydration(&mut self, session_id: &str) {
        let Some((attempt, request)) = self
            .drivers
            .get_mut(session_id)
            .and_then(|d| Some((d.live_attempt, d.sync.request_hydration()?)))
        else {
            return;
        };
        self.spawn_hydration(session_id, attempt, request);
    }

    fn spawn_hydration(
        &self,
        session_id: &str,
        attempt: Option<AttemptId>,
        request: HydrationRequest,
    ) {
        let Some(driver) = self.drivers.get(session_id).map(|d| d.instance) else {
            return;
        };
        let id = session_id.to_owned();
        self.spawn_msg(move |sessions| async move {
            let result = sessions.conversation_snapshot(&id).await;
            Msg::Hydrated(Box::new((id, driver, attempt, request, result)))
        });
    }

    pub(crate) fn hydrated(
        &mut self,
        session_id: &str,
        instance: DriverInstance,
        attempt: Option<AttemptId>,
        request: &HydrationRequest,
        result: Result<ConversationPage, SessionError>,
    ) {
        if !self.is_current_driver(session_id, instance) {
            return;
        }
        let failure = match result {
            Ok(page) => {
                let outcome = self.drivers.get_mut(session_id).map(|d| {
                    let current = attempt.is_none() || d.live_attempt == attempt;
                    let applied = d.try_apply(|s| {
                        s.finish_hydration_page(
                            request,
                            &page.snapshot,
                            &page.items,
                            page.next_cursor.as_deref(),
                        )
                    });
                    (current, applied)
                });
                match outcome {
                    Some((current, Ok(applied))) => {
                        if current {
                            self.sessions.set_live_session(session_id, true);
                        }
                        self.publish(session_id, applied);
                        self.saved_hydrated(session_id, page.snapshot);
                        if current {
                            self.emit(CoreEvent::SessionHydrated {
                                session_id: session_id.to_owned(),
                            });
                        }
                        let empty = self
                            .drivers
                            .get(session_id)
                            .is_some_and(|d| d.row_count() == 0);
                        self.request_older(session_id, empty);
                        self.emit_paging(session_id);
                        self.terminals_after_hydration(session_id);
                        return;
                    }
                    Some((_, Err(error))) => {
                        let failure = HydrationFailure::Malformed {
                            message: error.to_string(),
                        };
                        self.session_error(session_id, error);
                        failure
                    }
                    None => return,
                }
            }
            Err(error) => {
                let failure = hydration_failure(&error);
                let error = CoreError::from(error);
                if !error.requires_sign_in() {
                    self.session_error(session_id, error);
                }
                failure
            }
        };
        let current = self
            .drivers
            .get_mut(session_id)
            .is_some_and(|d| d.sync.hydration_failed(request));
        self.sessions.set_live_session(session_id, false);
        if let (true, Some(attempt)) = (current, attempt) {
            self.stream_input(
                session_id,
                StreamInput::HydrationFailed { attempt, failure },
            );
        }
    }

    pub(crate) fn publish(&mut self, session_id: &str, applied: Applied) {
        if let Some(driver) = self.drivers.get_mut(session_id) {
            driver.revision = applied.revision;
        }
        if let Some(change) = applied.change {
            self.emit(CoreEvent::TranscriptChanged {
                session_id: session_id.to_owned(),
                revision: applied.revision,
                change,
            });
        }
        if let Some(decisions) = applied.decisions {
            self.emit(CoreEvent::DecisionsChanged {
                session_id: session_id.to_owned(),
                decisions,
            });
        }
        if let Some(message) = applied.effects.error {
            self.emit(CoreEvent::SessionFailure {
                session_id: session_id.to_owned(),
                message,
            });
        }
        if let Some(request) = applied.effects.browser_action {
            let r = BrowserActionRequest::from(request);
            self.emit(CoreEvent::BrowserActionRequested {
                session_id: r.session_id,
                action_id: r.action_id,
                action: r.action,
                args_json: r.args_json,
            });
        }
        if let Some(entry) = applied.effects.journal_entry {
            self.emit(CoreEvent::SessionJournalAppended {
                session_id: session_id.to_owned(),
                entry: core::session_journal::JournalEntry::from_value(&entry).ok(),
            });
        }
        if let Some(environment) = applied.effects.changed_files_environment {
            let (sessions, id) = (Arc::clone(&self.sessions), session_id.to_owned());
            self.host.spawn(async move {
                sessions.invalidate_changed_files(&id, &environment).await;
            });
        }
        if let Some(request) = applied.hydrate {
            let attempt = self.drivers.get(session_id).and_then(|d| d.live_attempt);
            self.spawn_hydration(session_id, attempt, request);
        }
    }

    pub(crate) fn sync_list_rows(&mut self, rows: &[omnigent_protocol::SessionListItem]) {
        for id in self.open_ids() {
            let Some(res) = self
                .drivers
                .get_mut(&id)
                .map(|d| d.try_apply(|s| s.handle_list_rows(rows)))
            else {
                continue;
            };
            match res {
                Ok(applied) => {
                    self.publish(&id, applied);
                    self.publish_terminals(&id);
                }
                Err(error) => self.session_error(&id, error),
            }
        }
    }

    pub(crate) fn sync_removed(&mut self, ids: &[String]) {
        for id in self.open_ids() {
            if self
                .drivers
                .get_mut(&id)
                .is_some_and(|d| d.sync.handle_removed(ids))
            {
                self.close_session(&id);
                self.emit(CoreEvent::SessionClosed { session_id: id });
            }
        }
    }

    pub(crate) fn history_message(&mut self, message: HistoryMsg) {
        match message {
            HistoryMsg::Load(session_id) => {
                if self.request_older(&session_id, true) {
                    self.emit_paging(&session_id);
                }
            }
            HistoryMsg::Loaded(p) => {
                if self.is_current_driver(&p.0, p.1) {
                    self.history_read_finished(&p.0, &p.2, p.3);
                }
            }
        }
    }

    fn request_older(&mut self, session_id: &str, publish: bool) -> bool {
        if self.saved.offline.is_some() {
            return false;
        }
        let Some(driver) = self.drivers.get_mut(session_id) else {
            return false;
        };
        let Some(request) = (if publish {
            driver.sync.begin_older_history()
        } else {
            driver.sync.next_older_history()
        }) else {
            return false;
        };
        let instance = driver.instance;
        match driver.history_ahead.take() {
            Some(PageAhead::Fetching {
                request: active, ..
            }) if active == request => {
                driver.history_ahead = Some(PageAhead::Fetching { request, publish });
                return publish;
            }
            Some(PageAhead::Ready {
                request: cached,
                page,
            }) if cached == request => {
                if publish {
                    driver.history_ahead = Some(PageAhead::Fetching {
                        request: request.clone(),
                        publish,
                    });
                    post(
                        &self.sender(),
                        Msg::History(HistoryMsg::Loaded(Box::new((
                            session_id.to_owned(),
                            instance,
                            request,
                            Ok(page),
                        )))),
                    );
                } else {
                    driver.history_ahead = Some(PageAhead::Ready { request, page });
                }
                return publish;
            }
            _ => {}
        }
        driver.history_ahead = Some(PageAhead::Fetching {
            request: request.clone(),
            publish,
        });
        let id = session_id.to_owned();
        self.spawn_msg(move |sessions| async move {
            let res = sessions
                .history_page(&id, Some(&request.cursor), OLDER_HISTORY_PAGE_LIMIT)
                .await;
            Msg::History(HistoryMsg::Loaded(Box::new((id, instance, request, res))))
        });
        true
    }

    fn history_read_finished(
        &mut self,
        session_id: &str,
        request: &OlderHistoryRequest,
        result: Result<HistoryPage, SessionError>,
    ) {
        let Some(driver) = self.drivers.get_mut(session_id) else {
            return;
        };
        let Some(PageAhead::Fetching {
            request: active,
            publish,
        }) = &driver.history_ahead
        else {
            return;
        };
        if active != request {
            return;
        }
        let publish = *publish;
        driver.history_ahead = None;
        if publish {
            self.older_loaded(session_id, request, result);
        } else if driver.sync.next_older_history().as_ref() == Some(request)
            && let Ok(page) = result
        {
            driver.history_ahead = Some(PageAhead::Ready {
                request: request.clone(),
                page,
            });
        }
    }

    fn older_loaded(
        &mut self,
        session_id: &str,
        request: &OlderHistoryRequest,
        result: Result<HistoryPage, SessionError>,
    ) {
        let Some(driver) = self.drivers.get_mut(session_id) else {
            return;
        };
        let (awaited, shown_before) = (driver.sync.history_paging().is_loading, driver.row_count());
        let applied = result.map_err(CoreError::from).and_then(|page| {
            driver.try_apply(|s| {
                s.finish_older_history(request, &page.items, page.next_cursor.as_deref())
            })
        });
        match applied {
            Ok(applied) => {
                self.publish(session_id, applied);
                self.save_conversation(session_id);
                let shows_nothing = self
                    .drivers
                    .get(session_id)
                    .is_some_and(|d| d.row_count() == shown_before);
                if awaited && shows_nothing && self.request_older(session_id, true) {
                    return;
                }
                self.request_older(session_id, false);
            }
            Err(error) => {
                if self
                    .drivers
                    .get_mut(session_id)
                    .is_some_and(|d| d.sync.older_history_failed(request))
                {
                    self.session_error(session_id, error);
                }
            }
        }
        self.emit_paging(session_id);
    }

    pub(crate) fn emit_paging(&mut self, session_id: &str) {
        let Some(driver) = self.drivers.get_mut(session_id) else {
            return;
        };
        let paging = driver.sync.history_paging();
        if driver.paging != Some(paging) {
            driver.paging = Some(paging);
            self.emit(CoreEvent::HistoryPagingChanged {
                session_id: session_id.to_owned(),
                has_older: paging.has_older,
                is_loading: paging.is_loading,
            });
        }
    }
}
