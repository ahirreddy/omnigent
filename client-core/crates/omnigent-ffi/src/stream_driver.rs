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
use omnigent_core::reconcile::{HistoryPaging, HydrationRequest, OlderHistoryRequest, SyncError};
use omnigent_core::reducer;
use omnigent_core::sessions::OLDER_HISTORY_PAGE_LIMIT;

use crate::engine::{Engine, Msg};
use crate::errors::{CoreError, core_error};
use crate::events::{CoreEvent, ErrorScope};
use crate::host::{ByteSink, SinkEvent, StreamHandle};
use crate::remote_browser::BrowserActionRequest;
use crate::runtime::post;
use crate::sync::{Applied, ConversationSync};
use crate::terminal::TerminalView;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct DriverInstance(u64);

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

pub(crate) enum HistoryMsg {
    Load(String),
    Loaded {
        session_id: String,
        driver: DriverInstance,
        request: OlderHistoryRequest,
        result: Box<Result<HistoryPage, SessionError>>,
    },
}

pub(crate) struct SessionDriver {
    pub(crate) instance: DriverInstance,
    pub(crate) sync: Arc<ConversationSync>,
    machine: Option<SessionStream<SplitMix64>>,
    pub(crate) handles: HashMap<AttemptId, Arc<dyn StreamHandle>>,
    pub(crate) timers: HashMap<u64, AbortHandle>,
    live_attempt: Option<AttemptId>,
    revision: u64,
    pub(crate) terminals: omnigent_core::terminal::TerminalInventory,
    pub(crate) terminal_view: Option<TerminalView>,
    pub(crate) terminal_tick: Option<AbortHandle>,
    stream_keyed: bool,
    pub(crate) paging: Option<HistoryPaging>,
    history_ahead: Option<PageAhead>,
    pub(crate) saved: crate::cache_driver::DriverSaved,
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
        SessionError::Transport(error) => {
            HydrationFailure::Connection(ConnectionFailure::Transport(error.clone()))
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
                    sync: ConversationSync::create(session_id),
                    machine,
                    handles: HashMap::new(),
                    timers: HashMap::new(),
                    live_attempt: None,
                    revision: 0,
                    terminals: omnigent_core::terminal::TerminalInventory::new(session_id),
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
        self.emit_reset(session_id);
        if let Some(driver) = self.drivers.get_mut(session_id) {
            driver.saved.offline_reported = false;
        }
        self.report_session_offline(session_id);
        if !self.is_connected() {
            return;
        }
        if self.is_demo() {
            if let Some(driver) = self.drivers.get(session_id) {
                let request = driver.sync.open_stream_raw();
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

    fn emit_reset(&mut self, session_id: &str) {
        if let Some(driver) = self.drivers.get_mut(session_id) {
            driver.paging = None;
        }
        self.emit_transcript_reset(session_id);
        self.emit_paging(session_id);
    }

    pub(crate) fn emit_transcript_reset(&self, session_id: &str) {
        let Some(driver) = self.drivers.get(session_id) else {
            return;
        };
        self.emit(CoreEvent::TranscriptReset {
            session_id: session_id.to_owned(),
            revision: driver.revision,
            rows: driver.sync.rows(),
            header: driver.sync.header(),
            sections: driver.sync.sections(),
            decisions: driver.sync.decisions(),
        });
    }

    pub(crate) fn close_session(&mut self, session_id: &str) {
        self.save_pending(session_id);
        self.stream_input(session_id, StreamInput::Stop);
        let Some(driver) = self.drivers.remove(session_id) else {
            return;
        };
        for timer in driver.timers.values() {
            timer.abort();
        }
        if let Some(tick) = &driver.terminal_tick {
            tick.abort();
        }
        for handle in driver.handles.values() {
            handle.cancel();
        }
        driver.sync.stop_raw();
        self.sessions.set_live_session(session_id, false);
        self.sessions.clear_stream_log(session_id);
    }

    pub(crate) fn is_current_driver(&self, session_id: &str, instance: DriverInstance) -> bool {
        self.drivers
            .get(session_id)
            .is_some_and(|driver| driver.instance == instance)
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
            let keyed = self
                .drivers
                .get(session_id)
                .is_some_and(|driver| driver.stream_keyed);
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
                if let Some(handle) = self
                    .drivers
                    .get_mut(session_id)
                    .and_then(|driver| driver.handles.remove(&attempt))
                {
                    handle.cancel();
                }
            }
            StreamOutput::ScheduleTimer { token, delay_ms } => {
                let Some(driver) = self.drivers.get(session_id).map(|driver| driver.instance)
                else {
                    return;
                };
                let tx = self.sender();
                let id = session_id.to_owned();
                let timer = self.host.after(delay_ms, move || {
                    post(
                        &tx,
                        Msg::Stream {
                            session_id: id,
                            driver,
                            input: StreamInput::TimerFired { token },
                        },
                    );
                });
                if let Some(driver) = self.drivers.get_mut(session_id) {
                    driver.timers.insert(token.id, timer);
                }
            }
            StreamOutput::CancelTimer { token } => {
                if let Some(timer) = self
                    .drivers
                    .get_mut(session_id)
                    .and_then(|driver| driver.timers.remove(&token.id))
                {
                    timer.abort();
                }
            }
            StreamOutput::StateChanged { state } => self.stream_state(session_id, state),
            StreamOutput::Ready { attempt, .. } => {
                let Some(driver) = self.drivers.get_mut(session_id) else {
                    return;
                };
                driver.live_attempt = Some(attempt);
                let request = driver.sync.open_stream_raw();
                self.spawn_hydration(session_id, Some(attempt), request);
            }
            StreamOutput::Event { attempt, event } => self.stream_event(session_id, attempt, event),
        }
    }

    pub(crate) fn keep_stream_handle(
        &mut self,
        session_id: &str,
        attempt: AttemptId,
        handle: Arc<dyn StreamHandle>,
    ) {
        if let Some(driver) = self.drivers.get_mut(session_id) {
            driver.handles.insert(attempt, handle);
        } else {
            handle.cancel();
        }
    }

    fn open_stream(&mut self, session_id: &str, attempt: AttemptId) {
        let Some(driver) = self.drivers.get(session_id).map(|driver| driver.instance) else {
            return;
        };
        if !self.sessions.stream_needs_host(session_id) {
            self.open_routed_stream(session_id, attempt);
            return;
        }
        let sessions = Arc::clone(&self.sessions);
        let tx = self.sender();
        let id = session_id.to_owned();
        self.host.spawn(async move {
            sessions.resolve_session_host(&id).await;
            post(
                &tx,
                Msg::StreamRouted {
                    session_id: id,
                    driver,
                    attempt,
                },
            );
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
            .filter(|driver| driver.instance == instance)
            .and_then(|driver| driver.machine.as_ref())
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
            Ok(mut request) => {
                if let Some(key) = slice_key {
                    request.headers.push(core::http::HttpHeader::new(
                        omnigent_core::SLICE_KEY_HEADER,
                        key,
                    ));
                }
                request
            }
            Err(error) => {
                self.error(
                    ErrorScope::Session {
                        session_id: session_id.to_owned(),
                    },
                    error.clone().into(),
                );
                self.stream_input(
                    session_id,
                    StreamInput::OpenFailed {
                        attempt,
                        error: core::http::TransportError::Other {
                            message: error.to_string(),
                        },
                    },
                );
                return;
            }
        };
        let tx = self.sender();
        let id = session_id.to_owned();
        let sink = ByteSink::new(move |event| {
            let input = match event {
                SinkEvent::Response(head) => StreamInput::Response { attempt, head },
                SinkEvent::Chunk(bytes) => StreamInput::Chunk { attempt, bytes },
                SinkEvent::Finished(result) => StreamInput::Finished { attempt, result },
            };
            post(
                &tx,
                Msg::Stream {
                    session_id: id.clone(),
                    driver: instance,
                    input,
                },
            );
        });
        match streams.open_stream(request, sink) {
            Ok(handle) => self.keep_stream_handle(session_id, attempt, handle),
            Err(error) => self.stream_input(session_id, StreamInput::OpenFailed { attempt, error }),
        }
    }

    fn stream_state(&mut self, session_id: &str, state: ConnectionState) {
        let live = matches!(state, ConnectionState::Live);
        if !live && !matches!(state, ConnectionState::Connecting) {
            if let Some(driver) = self.drivers.get_mut(session_id) {
                driver.live_attempt = None;
                driver.sync.close_stream_raw();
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
        let Some(driver) = self.drivers.get(session_id) else {
            return;
        };
        let value = event.into_value();
        self.sessions
            .record_stream_log(session_id, &value, self.host.now_ms());
        let decoded = reducer::decode_event(value.clone(), session_id);
        let sync = Arc::clone(&driver.sync);
        if let Ok(Some(decoded)) = &decoded {
            self.sessions.record_stream_event(session_id, decoded);
        }
        let applied = sync.handle_event_raw(value);
        if let Ok(Some(decoded)) = &decoded {
            self.terminal_event(session_id, decoded);
            if applied.is_ok() {
                self.saved_streamed(session_id, decoded);
            }
        }
        match applied {
            Ok(applied) => self.publish(session_id, applied),
            Err(SyncError::BufferOverflow { limit }) => {
                sync.close_stream_raw();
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
            Err(error) => self.error(
                ErrorScope::Session {
                    session_id: session_id.to_owned(),
                },
                core_error(error),
            ),
        }
    }

    pub(crate) fn expect_turn(&mut self, session_id: &str, expectation: u64) {
        let Some(driver) = self.drivers.get(session_id) else {
            return;
        };
        let applied = driver.sync.expect_turn_raw(expectation);
        self.publish(session_id, applied);
        let tx = self.sender();
        let ended = core::ClientEvent::TurnExpectationEnded {
            session_id: session_id.to_owned(),
            expectation,
        };
        drop(
            self.host
                .after(core::reconcile::TURN_EXPECTATION_MS, move || {
                    post(&tx, Msg::Client(ended));
                }),
        );
    }

    pub(crate) fn end_turn_expectation(&mut self, session_id: &str, expectation: u64) {
        if let Some(driver) = self.drivers.get(session_id) {
            let applied = driver.sync.end_turn_expectation_raw(expectation);
            self.publish(session_id, applied);
        }
    }

    pub(crate) fn request_hydration(&self, session_id: &str) {
        if let Some(driver) = self.drivers.get(session_id)
            && let Some(request) = driver.sync.request_hydration_raw()
        {
            self.spawn_hydration(session_id, driver.live_attempt, request);
        }
    }

    fn spawn_hydration(
        &self,
        session_id: &str,
        attempt: Option<AttemptId>,
        request: HydrationRequest,
    ) {
        let Some(driver) = self.drivers.get(session_id).map(|driver| driver.instance) else {
            return;
        };
        let sessions = Arc::clone(&self.sessions);
        let tx = self.sender();
        let id = session_id.to_owned();
        self.host.spawn(async move {
            let result = sessions.conversation_snapshot(&id).await;
            post(
                &tx,
                Msg::Hydrated {
                    session_id: id,
                    driver,
                    attempt,
                    request,
                    result: Box::new(result),
                },
            );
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
        let Some(driver) = self
            .drivers
            .get(session_id)
            .filter(|driver| driver.instance == instance)
        else {
            return;
        };
        let scope = ErrorScope::Session {
            session_id: session_id.to_owned(),
        };
        let failure = match result {
            Ok(page) => match driver.sync.finish_hydration_raw(
                request,
                &page.snapshot,
                &page.items,
                page.next_cursor.as_deref(),
            ) {
                Ok(applied) => {
                    let current = attempt.is_none() || driver.live_attempt == attempt;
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
                    self.prepare_older_history(session_id);
                    self.emit_paging(session_id);
                    self.terminals_after_hydration(session_id);
                    return;
                }
                Err(error) => {
                    let failure = HydrationFailure::Malformed {
                        message: error.to_string(),
                    };
                    self.error(scope, error);
                    failure
                }
            },
            Err(error) => {
                let failure = hydration_failure(&error);
                let error = CoreError::from(error);
                if !error.requires_sign_in() {
                    self.error(scope, error);
                }
                failure
            }
        };
        let current = driver.sync.hydration_failed_raw(request);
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
            let request = BrowserActionRequest::from(request);
            self.emit(CoreEvent::BrowserActionRequested {
                session_id: request.session_id,
                action_id: request.action_id,
                action: request.action,
                args_json: request.args_json,
            });
        }
        if let Some(entry) = applied.effects.journal_entry {
            let entry = omnigent_core::session_journal::JournalEntry::from_value(&entry).ok();
            self.emit(CoreEvent::SessionJournalAppended {
                session_id: session_id.to_owned(),
                entry,
            });
        }
        if let Some(environment) = applied.effects.changed_files_environment {
            let sessions = Arc::clone(&self.sessions);
            let id = session_id.to_owned();
            self.host.spawn(async move {
                sessions.invalidate_changed_files(&id, &environment).await;
            });
        }
        if let Some(request) = applied.hydrate {
            let attempt = self
                .drivers
                .get(session_id)
                .and_then(|driver| driver.live_attempt);
            self.spawn_hydration(session_id, attempt, request);
        }
    }

    pub(crate) fn sync_list_rows(&mut self, rows: &[omnigent_protocol::SessionListItem]) {
        let syncs: Vec<(String, Arc<ConversationSync>)> = self
            .drivers
            .iter()
            .map(|(id, driver)| (id.clone(), Arc::clone(&driver.sync)))
            .collect();
        for (id, sync) in syncs {
            match sync.handle_list_rows_raw(rows) {
                Ok(applied) => {
                    self.publish(&id, applied);
                    self.publish_terminals(&id);
                }
                Err(error) => self.error(ErrorScope::Session { session_id: id }, error),
            }
        }
    }

    pub(crate) fn sync_removed(&mut self, ids: &[String]) {
        let open: Vec<String> = self.drivers.keys().cloned().collect();
        for id in open {
            if self
                .drivers
                .get(&id)
                .is_some_and(|driver| driver.sync.handle_removed_raw(ids))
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
            HistoryMsg::Loaded {
                session_id,
                driver,
                request,
                result,
            } => {
                if self.is_current_driver(&session_id, driver) {
                    self.history_read_finished(&session_id, &request, *result);
                }
            }
        }
    }

    fn prepare_older_history(&mut self, session_id: &str) {
        let empty = self
            .drivers
            .get(session_id)
            .is_some_and(|driver| driver.sync.transcript_row_count_raw() == 0);
        self.request_older(session_id, empty);
    }

    fn request_older(&mut self, session_id: &str, publish: bool) -> bool {
        if self.saved.offline.is_some() {
            return false;
        }
        let Some(driver) = self.drivers.get_mut(session_id) else {
            return false;
        };
        let request = if publish {
            driver.sync.begin_older_history_raw()
        } else {
            driver.sync.next_older_history_raw()
        };
        let Some(request) = request else {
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
                        Msg::History(HistoryMsg::Loaded {
                            session_id: session_id.to_owned(),
                            driver: instance,
                            request,
                            result: Box::new(Ok(page)),
                        }),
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
        let sessions = Arc::clone(&self.sessions);
        let tx = self.sender();
        let id = session_id.to_owned();
        self.host.spawn(async move {
            let result = sessions
                .history_page(&id, Some(&request.cursor), OLDER_HISTORY_PAGE_LIMIT)
                .await;
            post(
                &tx,
                Msg::History(HistoryMsg::Loaded {
                    session_id: id,
                    driver: instance,
                    request,
                    result: Box::new(result),
                }),
            );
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
        } else if driver.sync.next_older_history_raw().as_ref() == Some(request)
            && let Ok(page) = result
        {
            driver.history_ahead = Some(PageAhead::Ready {
                request: request.clone(),
                page,
            });
        }
    }

    pub(crate) fn older_loaded(
        &mut self,
        session_id: &str,
        request: &OlderHistoryRequest,
        result: Result<HistoryPage, SessionError>,
    ) {
        let Some(sync) = self
            .drivers
            .get(session_id)
            .map(|driver| Arc::clone(&driver.sync))
        else {
            return;
        };
        let awaited = sync.history_paging_raw().is_loading;
        let shown_before = sync.transcript_row_count_raw();
        let applied = result.map_err(CoreError::from).and_then(|page| {
            sync.finish_older_history_raw(request, &page.items, page.next_cursor.as_deref())
        });
        match applied {
            Ok(applied) => {
                self.publish(session_id, applied);
                self.save_conversation(session_id);
                let shows_nothing = sync.transcript_row_count_raw() == shown_before;
                if awaited && shows_nothing && self.request_older(session_id, true) {
                    return;
                }
                self.request_older(session_id, false);
            }
            Err(error) => {
                if sync.older_history_failed_raw(request) {
                    self.error(
                        ErrorScope::Session {
                            session_id: session_id.to_owned(),
                        },
                        error,
                    );
                }
            }
        }
        self.emit_paging(session_id);
    }

    pub(crate) fn emit_paging(&mut self, session_id: &str) {
        let Some(driver) = self.drivers.get_mut(session_id) else {
            return;
        };
        let paging = driver.sync.history_paging_raw();
        if driver.paging == Some(paging) {
            return;
        }
        driver.paging = Some(paging);
        self.emit(CoreEvent::HistoryPagingChanged {
            session_id: session_id.to_owned(),
            has_older: paging.has_older,
            is_loading: paging.is_loading,
        });
    }
}
