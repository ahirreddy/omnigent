//! Engine actor: owns the updates socket machine, session drivers, attention tracker, and listeners.

use std::collections::{BTreeMap, BTreeSet, HashMap};
use std::fmt;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};

use futures::StreamExt;
use futures::channel::mpsc::{self, UnboundedReceiver, UnboundedSender};
use futures::channel::oneshot;
use futures::future::AbortHandle;
use omnigent_core as core;
use omnigent_core::auth::SecretString;
use omnigent_core::auth::endpoint::ServerEndpoint;
use omnigent_core::demo::DemoTransport;
use omnigent_core::items::ConversationPage;
use omnigent_core::notifications::attention::{AttentionTracker, ViewContext, unread_badge_ids};
use omnigent_core::realtime::{
    AttemptId, ConnectionState, JitterSource, SessionUpdates, SocketMessage, SplitMix64,
    StreamInput, UpdatesConfig, UpdatesFrame, UpdatesInput, UpdatesOutput, WatchError,
};
use omnigent_core::sessions::MUTED_LABEL;
use omnigent_core::terminal::{TerminalError, TerminalResource};
use omnigent_core::{ClientEvent, SessionError};
use omnigent_protocol::{FromWire, SessionListItem};
use serde_json::Value;

use crate::errors::{CoreError, SessionErrorKind, core_error};
use crate::events::{
    AuthenticationMode, ConnectedServer, ConnectionPhase, CoreEvent, CoreListener, ErrorScope,
    SignInMethod,
};
use crate::host::{EventStreamTransport, WebSocketHandle, WebSocketTransport};
use crate::list_driver::ListMsg;
use crate::runtime::{Host, Sessions, abort_map, abort_opt, post, socket_callbacks};
use crate::sessions::SessionListChange;
use crate::stream_driver::{DriverInstance, HistoryMsg, SessionDriver};

const INVENTORY_REFRESH_DELAY_MS: u64 = 3_000;
pub(crate) const DEMO_TICK_MS: u64 = 120;
const MAX_WATCHED: usize = core::realtime::MAX_WATCHED_SESSIONS;
pub(crate) const WATCH_COALESCE_MS: u64 = 200;

pub(crate) fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(PoisonError::into_inner)
}

#[derive(Default)]
pub(crate) struct Listeners {
    next_id: AtomicU64,
    entries: Mutex<Vec<(u64, Arc<dyn CoreListener>)>>,
}

impl fmt::Debug for Listeners {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("Listeners")
            .field("count", &lock(&self.entries).len())
            .finish_non_exhaustive()
    }
}

impl Listeners {
    pub(crate) fn add(&self, listener: Arc<dyn CoreListener>) -> u64 {
        let id = self.next_id.fetch_add(1, Ordering::Relaxed);
        lock(&self.entries).push((id, listener));
        id
    }

    #[cfg(test)]
    pub(crate) fn remove(&self, id: u64) -> bool {
        let mut entries = lock(&self.entries);
        let before = entries.len();
        entries.retain(|(entry, _)| *entry != id);
        entries.len() != before
    }

    fn emit(&self, event: &CoreEvent) {
        let listeners: Vec<_> = lock(&self.entries)
            .iter()
            .map(|(_, l)| Arc::clone(l))
            .collect();
        for listener in listeners {
            listener.on_event(event.clone());
        }
    }
}

#[derive(Debug, Clone)]
pub(crate) struct Link {
    pub(crate) endpoint: ServerEndpoint,
    pub(crate) bearer: Option<SecretString>,
}

#[derive(Debug, Clone)]
pub(crate) struct SignInContext {
    pub(crate) base_url: String,
    pub(crate) server_name: Option<String>,
    pub(crate) mode: AuthenticationMode,
    pub(crate) methods: Vec<SignInMethod>,
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub(crate) struct View {
    pub(crate) active_session_id: Option<String>,
    pub(crate) focused: bool,
}

pub(crate) struct Socket {
    pub(crate) attempt: AttemptId,
    pub(crate) handle: Option<Arc<dyn WebSocketHandle>>,
    pub(crate) outbox: Option<UnboundedSender<SocketMessage>>,
}

pub(crate) type HydratedPayload = (
    String,
    DriverInstance,
    Option<AttemptId>,
    core::reconcile::HydrationRequest,
    Result<ConversationPage, SessionError>,
);

#[allow(
    clippy::large_enum_variant,
    reason = "an event is handed straight to the host's listener; boxing each emit buys nothing"
)]
pub(crate) enum Msg {
    Phase(ConnectionPhase),
    Connected(Link, ConnectedServer, Option<SignInContext>),
    Disconnected(ConnectionPhase),
    BearerRotated(SecretString, Option<u64>),
    Client(ClientEvent),
    Open(String),
    Close(String),
    Stream(String, DriverInstance, StreamInput),
    StreamRouted(String, DriverInstance, AttemptId),
    Hydrated(Box<HydratedPayload>),
    History(HistoryMsg),
    Updates(UpdatesInput),
    List(ListMsg),
    View(View),
    NotificationsAllowed(bool),
    AttentionDue,
    DemoTick,
    WatchDue,
    DemoKick,
    Foreground,
    Emit(CoreEvent),
    RefreshTerminals(String),
    TerminalsListed(String, Result<Vec<TerminalResource>, TerminalError>),
    TerminalsLoaded(String, Vec<TerminalResource>),
    TerminalUpserted(String, TerminalResource),
    TerminalRemoved(String, String),
    TerminalTick(String),
    Read(crate::read_driver::ReadMsg),
    Saved(crate::cache_driver::SavedMsg),
    EventsPublished(oneshot::Sender<()>),
    Shutdown,
}

#[derive(Clone)]
pub(crate) struct Transports {
    pub(crate) streams: Option<Arc<dyn EventStreamTransport>>,
    pub(crate) sockets: Option<Arc<dyn WebSocketTransport>>,
    pub(crate) demo: Option<Arc<DemoTransport>>,
}

pub(crate) struct Bridge(pub(crate) UnboundedSender<Msg>);

impl core::ClientListener for Bridge {
    fn on_event(&self, event: ClientEvent) {
        post(&self.0, Msg::Client(event));
    }
}

#[derive(Default)]
pub(crate) struct Attention {
    pub(crate) tracker: AttentionTracker,
    pub(crate) rows: BTreeMap<String, SessionListItem>,
    pub(crate) view: View,
    pub(crate) can_notify: bool,
    pub(crate) timer: Option<AbortHandle>,
    pub(crate) badge: BTreeSet<String>,
}

pub(crate) struct Engine {
    pub(crate) host: Host,
    pub(crate) transports: Transports,
    pub(crate) sessions: Arc<Sessions>,
    pub(crate) listeners: Arc<Listeners>,
    pub(crate) tx: UnboundedSender<Msg>,
    pub(crate) link: Option<Link>,
    pub(crate) sign_in: Option<SignInContext>,
    pub(crate) phase: ConnectionPhase,
    pub(crate) jitter: SplitMix64,
    pub(crate) updates: SessionUpdates<SplitMix64>,
    pub(crate) socket: Option<Socket>,
    pub(crate) updates_timers: HashMap<u64, AbortHandle>,
    pub(crate) drivers: HashMap<String, SessionDriver>,
    pub(crate) next_driver: u64,
    pub(crate) attention: Attention,
    pub(crate) read: core::read_state::ReadState,
    pub(crate) read_epoch: u64,
    pub(crate) unread: BTreeSet<String>,
    pub(crate) muted_unseen: BTreeSet<String>,
    pub(crate) list: crate::list_driver::ListWindow,
    pub(crate) demo_ticker: Option<AbortHandle>,
    pub(crate) watch_timer: Option<AbortHandle>,
    pub(crate) cache: Option<Arc<crate::message_cache::MessageCache>>,
    pub(crate) saved: crate::cache_driver::SavedState,
}

impl Engine {
    pub(crate) fn new(
        host: Host,
        transports: Transports,
        sessions: Arc<Sessions>,
        listeners: Arc<Listeners>,
        seed: u64,
    ) -> (Self, UnboundedReceiver<Msg>) {
        let (tx, rx) = mpsc::unbounded();
        let mut jitter = SplitMix64::new(seed);
        let updates = SessionUpdates::new(UpdatesConfig::default(), Self::seeded(&mut jitter));
        let engine = Self {
            host,
            transports,
            sessions,
            listeners,
            tx,
            link: None,
            sign_in: None,
            phase: ConnectionPhase::Disconnected,
            jitter,
            updates,
            socket: None,
            updates_timers: HashMap::new(),
            drivers: HashMap::new(),
            next_driver: 0,
            attention: Attention::default(),
            read: core::read_state::ReadState::new(),
            read_epoch: 0,
            unread: BTreeSet::new(),
            muted_unseen: BTreeSet::new(),
            list: crate::list_driver::ListWindow::default(),
            demo_ticker: None,
            watch_timer: None,
            cache: None,
            saved: crate::cache_driver::SavedState::default(),
        };
        (engine, rx)
    }

    pub(crate) fn seeded(jitter: &mut SplitMix64) -> SplitMix64 {
        SplitMix64::new((u64::from(jitter.next_u32()) << 32) | u64::from(jitter.next_u32()))
    }
    pub(crate) fn sender(&self) -> UnboundedSender<Msg> {
        self.tx.clone()
    }
    pub(crate) async fn run(mut self, mut rx: UnboundedReceiver<Msg>) {
        while let Some(msg) = rx.next().await {
            if !self.handle(msg) {
                break;
            }
        }
    }
    pub(crate) fn emit(&self, event: CoreEvent) {
        self.listeners.emit(&event);
    }
    pub(crate) fn error(&self, scope: ErrorScope, error: CoreError) {
        self.emit(CoreEvent::Error { scope, error });
    }
    pub(crate) fn session_error(&self, session_id: &str, error: CoreError) {
        self.error(
            ErrorScope::Session {
                session_id: session_id.to_owned(),
            },
            error,
        );
    }
    pub(crate) fn emit_sessions_upsert(&self, sessions: &[core::sessions::SessionSummary]) {
        self.emit_sessions(sessions, false);
    }
    pub(crate) fn emit_sessions_reset(&self, sessions: &[core::sessions::SessionSummary]) {
        self.emit_sessions(sessions, true);
    }
    fn emit_sessions(&self, sessions: &[core::sessions::SessionSummary], reset: bool) {
        let sessions = crate::macros::map_vec(sessions.to_vec());
        let change = if reset {
            SessionListChange::Reset { sessions }
        } else {
            SessionListChange::Upsert { sessions }
        };
        self.emit(CoreEvent::SessionListChanged { change });
    }
    pub(crate) fn failed_sign_in(state: &ConnectionState) -> Option<CoreError> {
        match state {
            ConnectionState::Failed { error } if error.requires_sign_in() => {
                Some(CoreError::from(error.clone()))
            }
            _ => None,
        }
    }
    pub(crate) fn spawn_msg<F>(&self, work: impl FnOnce(Arc<Sessions>) -> F)
    where
        F: Future<Output = Msg> + Send + 'static,
    {
        let (future, tx) = (work(Arc::clone(&self.sessions)), self.sender());
        self.host.spawn(async move { post(&tx, future.await) });
    }
    pub(crate) const fn viewer_id(&self) -> Option<&str> {
        match &self.phase {
            ConnectionPhase::Connected { server } => Some(server.user_id.as_str()),
            _ => None,
        }
    }
    pub(crate) fn fail_or_sign_in(&mut self, scope: ErrorScope, error: SessionError) {
        let error = CoreError::from(error);
        if error.requires_sign_in() {
            self.sign_in_lost(error);
        } else {
            self.error(scope, error);
        }
    }
    pub(crate) fn open_ids(&self) -> Vec<String> {
        self.drivers.keys().cloned().collect()
    }
    fn view_context(&self) -> ViewContext {
        ViewContext {
            active_session_id: self.attention.view.active_session_id.clone(),
            window_focused: self.attention.view.focused,
        }
    }
    pub(crate) const fn is_demo(&self) -> bool {
        self.transports.demo.is_some()
    }
    pub(crate) const fn is_connected(&self) -> bool {
        matches!(self.phase, ConnectionPhase::Connected { .. })
    }

    fn handle(&mut self, message: Msg) -> bool {
        match message {
            Msg::Phase(phase) => self.set_phase(phase),
            Msg::Connected(link, server, sign_in) => self.connected(link, server, sign_in),
            Msg::Disconnected(phase) => self.disconnected(phase),
            Msg::Saved(msg) => self.saved_message(msg),
            Msg::BearerRotated(bearer, expires_at_ms) => {
                if let Some(link) = self.link.as_mut() {
                    link.bearer = Some(bearer);
                    self.emit(CoreEvent::CredentialRotated { expires_at_ms });
                }
            }
            Msg::Client(event) => self.client_event(event),
            Msg::Open(id) => self.open_session(&id),
            Msg::Close(id) => self.close_session(&id),
            Msg::Stream(id, driver, input) => self.stream_message(&id, driver, input),
            Msg::StreamRouted(id, driver, attempt) => self.stream_routed(&id, driver, attempt),
            Msg::Hydrated(p) => self.hydrated(&p.0, p.1, p.2, &p.3, p.4),
            Msg::History(msg) => self.history_message(msg),
            Msg::Updates(input) => self.updates_input(input),
            Msg::List(msg) => self.list_message(msg),
            Msg::View(view) => self.set_view(view),
            Msg::NotificationsAllowed(allowed) => self.attention.can_notify = allowed,
            Msg::AttentionDue => self.attention_due(),
            Msg::DemoTick => self.demo_tick(),
            Msg::WatchDue => self.send_watch(),
            Msg::DemoKick => self.demo_kick(),
            Msg::Foreground => self.foreground(),
            Msg::Emit(event) => self.emit(event),
            Msg::RefreshTerminals(id) => self.refresh_terminals(&id),
            Msg::TerminalsListed(id, res) => self.terminals_listed(&id, res),
            Msg::TerminalsLoaded(id, list) => {
                self.update_terminals(&id, |t| t.apply_snapshot(list));
            }
            Msg::TerminalUpserted(id, term) => self.update_terminals(&id, |t| t.upsert(term)),
            Msg::TerminalRemoved(id, tid) => self.update_terminals(&id, |t| {
                t.remove(&tid);
            }),
            Msg::TerminalTick(id) => self.publish_terminals(&id),
            Msg::Read(msg) => self.read_message(msg),
            Msg::EventsPublished(reply) => reply.send(()).unwrap_or(()),
            Msg::Shutdown => {
                self.stop_realtime();
                for id in self.open_ids() {
                    self.close_session(&id);
                }
                return false;
            }
        }
        true
    }

    fn connected(&mut self, link: Link, server: ConnectedServer, sign_in: Option<SignInContext>) {
        self.link = Some(link);
        self.sign_in = sign_in;
        self.set_phase(ConnectionPhase::Connected {
            server: server.clone(),
        });
        self.read_epoch = self.read_epoch.wrapping_add(1);
        self.reset_list_window();
        self.saved_connected(&server);
        self.begin_realtime(false);
        self.first_sidebar_read();
    }

    fn disconnected(&mut self, phase: ConnectionPhase) {
        self.stop_realtime();
        self.link = None;
        self.set_phase(phase);
    }

    fn set_phase(&mut self, phase: ConnectionPhase) {
        if self.phase != phase {
            self.phase = phase.clone();
            self.emit(CoreEvent::ConnectionChanged { phase });
            self.saved_follows_phase();
        }
    }

    pub(crate) fn sign_in_lost(&mut self, reason: CoreError) {
        if !self.is_connected()
            || matches!(
                reason,
                CoreError::Session {
                    kind: SessionErrorKind::NotConnected,
                    ..
                }
            )
        {
            return;
        }
        self.stop_realtime();
        self.link = None;
        self.sessions.disconnect();
        let phase = self.sign_in.clone().map_or_else(
            || ConnectionPhase::Failed {
                server_url: match &self.phase {
                    ConnectionPhase::Connected { server } => server.base_url.clone(),
                    _ => String::new(),
                },
                error: reason.clone(),
            },
            |c| ConnectionPhase::SignInRequired {
                base_url: c.base_url,
                server_name: c.server_name,
                mode: c.mode,
                methods: c.methods,
                reason: Some(reason.clone()),
            },
        );
        self.set_phase(phase);
    }

    fn begin_realtime(&mut self, resume: bool) {
        if self.is_demo() {
            for id in self.open_ids() {
                self.request_hydration(&id);
                self.emit_session_link(&id, ConnectionState::Live);
            }
            return;
        }
        if self.transports.sockets.is_some() {
            self.updates_input(if resume {
                UpdatesInput::Resume
            } else {
                UpdatesInput::Start
            });
            self.send_watch();
        }
        for id in self.open_ids() {
            self.stream_input(
                &id,
                if resume {
                    StreamInput::Resume
                } else {
                    StreamInput::Start
                },
            );
        }
    }

    fn stop_realtime(&mut self) {
        self.cancel_list_timers();
        self.list.folders.cancel_poll();
        abort_opt(&mut self.attention.timer);
        self.attention.tracker.reset();
        self.attention.rows.clear();
        abort_opt(&mut self.watch_timer);
        self.updates_input(UpdatesInput::Stop);
        abort_map(&mut self.updates_timers);
        let demo_was_live = self.is_demo() && self.is_connected();
        for id in self.open_ids() {
            self.stream_input(&id, StreamInput::Stop);
            if demo_was_live {
                self.emit_session_link(&id, ConnectionState::Stopped);
            }
            if let Some(driver) = self.drivers.get_mut(&id) {
                driver.sync.close_stream();
            }
        }
        self.sessions.clear_live_sessions();
    }

    fn foreground(&mut self) {
        if self.is_connected() {
            self.begin_realtime(true);
            self.refresh_list();
            self.mark_viewed(core::read_state::SeenReason::Viewing);
        }
    }

    fn client_event(&mut self, event: ClientEvent) {
        match event {
            ClientEvent::ConnectionChanged { connected } if !connected && self.is_connected() => {
                self.sign_in_lost(CoreError::from(SessionError::Unauthorized { reason: None }));
            }
            ClientEvent::ConnectionChanged { .. } => {}
            ClientEvent::SessionsChanged { sessions } => {
                self.emit_sessions_upsert(&sessions);
                self.read_observe(&sessions);
                self.update_watch();
            }
            ClientEvent::SessionsRemoved { ids } => {
                self.list.remove_sessions(&ids);
                self.saved_list_removed(&ids);
                self.read_removed(&ids);
                self.emit(CoreEvent::SessionListChanged {
                    change: SessionListChange::Remove { ids },
                });
                self.update_watch();
            }
            ClientEvent::InventoryInvalidated => self.schedule_list_refresh(),
            ClientEvent::IntentTimerRequested { timer } => {
                let sessions = Arc::clone(&self.sessions);
                drop(self.host.after(timer.delay_ms(), move || {
                    sessions.intent_timer_elapsed(timer);
                }));
            }
            ClientEvent::HydrationRequested { session_id } => self.request_hydration(&session_id),
            ClientEvent::TurnExpected {
                session_id,
                expectation,
            } => {
                self.expect_turn(&session_id, expectation);
            }
            ClientEvent::TurnExpectationEnded {
                session_id,
                expectation,
            } => {
                self.end_turn_expectation(&session_id, expectation);
            }
            ClientEvent::ChangedFiles {
                session_id,
                environment_id,
                update,
            } => {
                if let Some(driver) = self.drivers.get_mut(&session_id) {
                    let applied = driver
                        .apply(|s| s.set_changed_files(&environment_id, update.clone().into()));
                    self.publish(&session_id, applied);
                }
                self.emit(CoreEvent::ChangedFiles {
                    session_id,
                    environment_id,
                    update,
                });
            }
        }
    }

    fn schedule_list_refresh(&mut self) {
        if self.list.refresh.is_none()
            && self.is_connected()
            && !matches!(self.updates.state(), ConnectionState::Live)
        {
            self.list.refresh = Some(self.host.post_after(
                INVENTORY_REFRESH_DELAY_MS,
                &self.tx,
                Msg::List(ListMsg::Refresh),
            ));
        }
    }

    pub(crate) fn update_watch(&mut self) {
        if !self.is_demo() && self.is_connected() && self.watch_timer.is_none() {
            self.watch_timer = Some(self.host.post_after(
                WATCH_COALESCE_MS,
                &self.tx,
                Msg::WatchDue,
            ));
        }
    }

    pub(crate) fn send_watch(&mut self) {
        abort_opt(&mut self.watch_timer);
        if self.is_demo() || !self.is_connected() {
            return;
        }
        let mut summaries = self.sessions.cached_summaries();
        summaries.sort_by(|l, r| {
            r.updated_at
                .cmp(&l.updated_at)
                .then_with(|| l.id.cmp(&r.id))
        });
        let (mut ids, mut seen) = (Vec::new(), BTreeSet::new());
        for id in self
            .drivers
            .keys()
            .cloned()
            .chain(summaries.into_iter().map(|s| s.id))
        {
            if ids.len() >= MAX_WATCHED {
                break;
            }
            if core::realtime::updates::is_valid_session_id(&id) && seen.insert(id.clone()) {
                ids.push(id);
            }
        }
        let watch = self.updates.set_watch(ids);
        self.apply_watch(watch);
    }

    pub(crate) fn apply_watch(&mut self, watch: Result<Vec<UpdatesOutput>, WatchError>) {
        match watch {
            Ok(outputs) => {
                for output in outputs {
                    self.updates_output(output);
                }
            }
            Err(error) => self.error(ErrorScope::SessionList, core_error(error)),
        }
    }

    fn updates_input(&mut self, input: UpdatesInput) {
        let now = self.host.now_ms();
        let was_watching = !self.updates.watch().is_empty();
        let outputs = self.updates.handle(now, input);
        let removed_last = was_watching
            && self.updates.watch().is_empty()
            && outputs.iter().any(|o| {
                matches!(
                    o,
                    UpdatesOutput::Frame {
                        frame: UpdatesFrame::Removed { .. }
                    }
                )
            });
        for output in outputs {
            self.updates_output(output);
        }
        if removed_last {
            self.recheck_empty_watch(now);
        }
    }

    pub(crate) fn updates_output(&mut self, output: UpdatesOutput) {
        match output {
            UpdatesOutput::Connect { attempt } => self.connect_socket(attempt),
            UpdatesOutput::Send { attempt, text } => {
                if let Some(outbox) = self
                    .socket
                    .as_ref()
                    .filter(|s| s.attempt == attempt)
                    .and_then(|s| s.outbox.as_ref())
                {
                    post(outbox, SocketMessage::Text(text));
                }
            }
            UpdatesOutput::Close {
                attempt,
                code,
                reason,
            } => {
                if let Some(socket) = self.socket.take_if(|s| s.attempt == attempt)
                    && let Some(handle) = &socket.handle
                {
                    handle.close(code, reason);
                }
            }
            UpdatesOutput::ScheduleTimer { token, delay_ms } => {
                let timer = self.host.post_after(
                    delay_ms,
                    &self.tx,
                    Msg::Updates(UpdatesInput::TimerFired { token }),
                );
                self.updates_timers.insert(token.id, timer);
            }
            UpdatesOutput::CancelTimer { token } => {
                if let Some(timer) = self.updates_timers.remove(&token.id) {
                    timer.abort();
                }
            }
            UpdatesOutput::StateChanged { state } => {
                self.sessions.updates_link_changed(&state);
                let sign_in = Self::failed_sign_in(&state);
                self.emit(CoreEvent::UpdatesLinkChanged {
                    state: state.into(),
                });
                if let Some(reason) = sign_in {
                    self.sign_in_lost(reason);
                }
            }
            UpdatesOutput::Live { resumed: true, .. } => {
                self.refresh_list();
                self.read_projects();
                self.emit(CoreEvent::HostsChanged);
            }
            UpdatesOutput::Live { resumed: false, .. } => {}
            UpdatesOutput::Frame { frame } => self.updates_frame(frame),
            UpdatesOutput::DiscoveryNotWatched { error, .. } => {
                self.error(ErrorScope::SessionList, core_error(error));
                self.refresh_list();
            }
        }
    }

    fn connect_socket(&mut self, attempt: AttemptId) {
        let (Some(link), Some(sockets)) = (self.link.clone(), self.transports.sockets.clone())
        else {
            return;
        };
        let path = "/v1/sessions/updates";
        let slice_key = self.sessions.modal_slice_key();
        let query: Vec<_> = slice_key
            .as_deref()
            .into_iter()
            .map(|k| (omnigent_core::SLICE_KEY_QUERY, k))
            .collect();
        let request = match link
            .endpoint
            .request_with("GET", path, &[], "application/json", link.bearer.as_ref())
            .and_then(|mut req| {
                req.url = link.endpoint.websocket_url(path, &query)?;
                Ok(req)
            }) {
            Ok(req) => req,
            Err(error) => {
                let message = error.to_string();
                self.error(ErrorScope::SessionList, error.into());
                self.updates_input(UpdatesInput::ConnectFailed {
                    attempt,
                    error: core::http::TransportError::Other { message },
                });
                return;
            }
        };
        let (on_ev, on_err) = socket_callbacks!(Msg::Updates, UpdatesInput, attempt);
        match self
            .host
            .open_socket(&self.tx, on_ev, |s| sockets.open_socket(request, s), on_err)
        {
            Ok((handle, outbox)) => {
                self.socket = Some(Socket {
                    attempt,
                    handle: Some(handle),
                    outbox: Some(outbox),
                });
            }
            Err(error) => self.updates_input(UpdatesInput::ConnectFailed { attempt, error }),
        }
    }

    fn updates_frame(&mut self, frame: UpdatesFrame) {
        match frame {
            UpdatesFrame::Snapshot { rows } | UpdatesFrame::Changed { rows } => {
                let raw: Vec<Value> = rows
                    .into_iter()
                    .map(|r| Value::Object(r.into_raw()))
                    .collect();
                let decoded: Vec<_> = raw
                    .iter()
                    .filter_map(|r| SessionListItem::from_value(r.clone()).ok())
                    .collect();
                if let Err(error) = self.sessions.apply_session_rows(raw) {
                    self.error(ErrorScope::SessionList, error.into());
                }
                self.sync_list_rows(&decoded);
                for row in decoded {
                    self.attention.rows.insert(row.id.clone(), row);
                }
                self.observe_attention();
            }
            UpdatesFrame::Removed { ids } => {
                self.sessions.remove_sessions(&ids);
                self.sync_removed(&ids);
                for id in &ids {
                    self.attention.rows.remove(id);
                }
                self.observe_attention();
            }
            UpdatesFrame::HostsChanged => self.emit(CoreEvent::HostsChanged),
            UpdatesFrame::ProjectsChanged => {
                self.emit(CoreEvent::ProjectsChanged);
                self.read_projects();
            }
            UpdatesFrame::Heartbeat => {}
            UpdatesFrame::Unknown { frame_type, .. } => {
                self.emit(CoreEvent::UnknownUpdate { frame_type });
            }
        }
    }

    fn demo_kick(&mut self) {
        if self.demo_ticker.is_none() {
            self.demo_ticker = Some(self.host.post_after(DEMO_TICK_MS, &self.tx, Msg::DemoTick));
        }
    }

    fn demo_tick(&mut self) {
        self.demo_ticker = None;
        let Some(demo) = self.transports.demo.clone() else {
            return;
        };
        demo.set_now(i64::try_from(self.host.unix_ms() / 1_000).unwrap_or(i64::MAX));
        let changed = demo.advance_replies();
        for id in &changed {
            self.request_hydration(id);
        }
        if !changed.is_empty() {
            self.refresh_list();
        }
        if demo.is_replying() {
            self.demo_kick();
        }
    }

    fn audible_rows(&self) -> Vec<SessionListItem> {
        self.attention
            .rows
            .values()
            .filter(|row| {
                let labels = row.labels.value();
                let muted = labels
                    .and_then(|l| l.get(MUTED_LABEL))
                    .is_some_and(|v| !v.is_empty());
                !muted
                    && !self.read.is_muted(&row.id)
                    && !self.read.mutes_filing(
                        row.owner.value().map(String::as_str),
                        row.project_id.value().map(String::as_str),
                        labels
                            .and_then(|l| l.get(core::sessions::PROJECT_LABEL))
                            .map(String::as_str),
                    )
            })
            .cloned()
            .collect()
    }

    pub(crate) fn observe_attention(&mut self) {
        let (view, rows, now) = (
            self.view_context(),
            self.audible_rows(),
            self.host.unix_ms(),
        );
        for n in self
            .attention
            .tracker
            .observe(&rows, &view, now, self.attention.can_notify)
        {
            self.emit(CoreEvent::Notification {
                notification: n.into(),
            });
        }
        self.schedule_attention(now);
        self.publish_badge();
    }

    pub(crate) fn publish_badge(&mut self) {
        let (view, rows) = (self.view_context(), self.audible_rows());
        let badge = unread_badge_ids(&rows, &view, |row| self.read.is_unread(&row.id));
        if badge != self.attention.badge {
            self.attention.badge.clone_from(&badge);
            self.emit(CoreEvent::BadgeChanged {
                session_ids: badge.into_iter().collect(),
            });
        }
    }

    fn schedule_attention(&mut self, now: u64) {
        abort_opt(&mut self.attention.timer);
        if let Some(deadline) = self.attention.tracker.next_deadline_ms() {
            self.attention.timer = Some(self.host.post_after(
                deadline.saturating_sub(now),
                &self.tx,
                Msg::AttentionDue,
            ));
        }
    }

    fn attention_due(&mut self) {
        self.attention.timer = None;
        let (view, now) = (self.view_context(), self.host.unix_ms());
        for n in self
            .attention
            .tracker
            .due(&view, now)
            .into_iter()
            .filter(|n| !self.read.is_muted(&n.session_id))
        {
            self.emit(CoreEvent::Notification {
                notification: n.into(),
            });
        }
        self.schedule_attention(now);
    }
}
