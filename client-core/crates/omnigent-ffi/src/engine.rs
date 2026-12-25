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
use omnigent_core::{ClientEvent, SessionError};
use omnigent_protocol::{FromWire, SessionListItem};
use serde_json::Value;

use crate::errors::{CoreError, SessionErrorKind, core_error};
use crate::events::{
    AuthenticationMode, ConnectedServer, ConnectionPhase, CoreEvent, CoreListener, ErrorScope,
    SignInMethod,
};
use crate::host::{EventStreamTransport, SocketEvent, WebSocketHandle, WebSocketTransport};
use crate::list_driver::ListMsg;
use crate::runtime::{Host, Sessions, abort_map, abort_opt, post};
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

    pub(crate) fn remove(&self, id: u64) -> bool {
        let mut entries = lock(&self.entries);
        let before = entries.len();
        entries.retain(|(entry, _)| *entry != id);
        entries.len() != before
    }

    fn emit(&self, event: &CoreEvent) {
        let listeners: Vec<Arc<dyn CoreListener>> = lock(&self.entries)
            .iter()
            .map(|(_, listener)| Arc::clone(listener))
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

#[allow(
    clippy::large_enum_variant,
    reason = "an event is handed straight to the host's listener; boxing each emit buys nothing"
)]
pub(crate) enum Msg {
    Phase(ConnectionPhase),
    Connected {
        link: Link,
        server: ConnectedServer,
        sign_in: Option<SignInContext>,
    },
    Disconnected {
        phase: ConnectionPhase,
    },
    BearerRotated {
        bearer: SecretString,
        expires_at_ms: Option<u64>,
    },
    Client(ClientEvent),
    Open(String),
    Close(String),
    Stream {
        session_id: String,
        driver: DriverInstance,
        input: StreamInput,
    },
    StreamRouted {
        session_id: String,
        driver: DriverInstance,
        attempt: AttemptId,
    },
    Hydrated {
        session_id: String,
        driver: DriverInstance,
        attempt: Option<AttemptId>,
        request: core::reconcile::HydrationRequest,
        result: Box<Result<ConversationPage, SessionError>>,
    },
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
    RefreshTerminals {
        session_id: String,
    },
    TerminalsListed {
        session_id: String,
        result: Result<
            Vec<omnigent_core::terminal::TerminalResource>,
            omnigent_core::terminal::TerminalError,
        >,
    },
    TerminalsLoaded {
        session_id: String,
        terminals: Vec<omnigent_core::terminal::TerminalResource>,
    },
    TerminalUpserted {
        session_id: String,
        terminal: omnigent_core::terminal::TerminalResource,
    },
    TerminalRemoved {
        session_id: String,
        terminal_id: String,
    },
    TerminalTick {
        session_id: String,
    },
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
        (
            Self {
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
            },
            rx,
        )
    }

    pub(crate) fn seeded(jitter: &mut SplitMix64) -> SplitMix64 {
        let high = u64::from(jitter.next_u32());
        let low = u64::from(jitter.next_u32());
        SplitMix64::new((high << 32) | low)
    }

    pub(crate) fn sender(&self) -> UnboundedSender<Msg> {
        self.tx.clone()
    }

    pub(crate) async fn run(mut self, mut rx: UnboundedReceiver<Msg>) {
        while let Some(message) = rx.next().await {
            if !self.handle(message) {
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
        self.emit(CoreEvent::SessionListChanged {
            change: SessionListChange::Upsert {
                sessions: sessions.iter().cloned().map(Into::into).collect(),
            },
        });
    }

    pub(crate) fn emit_sessions_reset(&self, sessions: &[core::sessions::SessionSummary]) {
        self.emit(CoreEvent::SessionListChanged {
            change: SessionListChange::Reset {
                sessions: sessions.iter().cloned().map(Into::into).collect(),
            },
        });
    }

    pub(crate) fn spawn_msg<F>(&self, work: impl FnOnce(Arc<Sessions>) -> F)
    where
        F: Future<Output = Msg> + Send + 'static,
    {
        let future = work(Arc::clone(&self.sessions));
        let tx = self.sender();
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

    #[allow(
        clippy::too_many_lines,
        reason = "flat message dispatch table for the single engine actor"
    )]
    fn handle(&mut self, message: Msg) -> bool {
        match message {
            Msg::Phase(phase) => self.set_phase(phase),
            Msg::Connected {
                link,
                server,
                sign_in,
            } => self.connected(link, server, sign_in),
            Msg::Disconnected { phase } => self.disconnected(phase),
            Msg::Saved(message) => self.saved_message(message),
            Msg::BearerRotated {
                bearer,
                expires_at_ms,
            } => {
                if let Some(link) = self.link.as_mut() {
                    link.bearer = Some(bearer);
                    self.emit(CoreEvent::CredentialRotated { expires_at_ms });
                }
            }
            Msg::Client(event) => self.client_event(event),
            Msg::Open(session_id) => self.open_session(&session_id),
            Msg::Close(session_id) => self.close_session(&session_id),
            Msg::Stream {
                session_id,
                driver,
                input,
            } => self.stream_message(&session_id, driver, input),
            Msg::StreamRouted {
                session_id,
                driver,
                attempt,
            } => self.stream_routed(&session_id, driver, attempt),
            Msg::Hydrated {
                session_id,
                driver,
                attempt,
                request,
                result,
            } => self.hydrated(&session_id, driver, attempt, &request, *result),
            Msg::History(message) => self.history_message(message),
            Msg::Updates(input) => self.updates_input(input),
            Msg::List(message) => self.list_message(message),
            Msg::View(view) => self.set_view(view),
            Msg::NotificationsAllowed(allowed) => self.attention.can_notify = allowed,
            Msg::AttentionDue => self.attention_due(),
            Msg::DemoTick => self.demo_tick(),
            Msg::WatchDue => self.send_watch(),
            Msg::DemoKick => self.demo_kick(),
            Msg::Foreground => self.foreground(),
            Msg::Emit(event) => self.emit(event),
            Msg::RefreshTerminals { session_id } => self.refresh_terminals(&session_id),
            Msg::TerminalsListed { session_id, result } => {
                self.terminals_listed(&session_id, result);
            }
            Msg::TerminalsLoaded {
                session_id,
                terminals,
            } => self.terminals_loaded(&session_id, terminals),
            Msg::TerminalUpserted {
                session_id,
                terminal,
            } => self.terminal_upserted(&session_id, terminal),
            Msg::TerminalRemoved {
                session_id,
                terminal_id,
            } => self.terminal_removed(&session_id, &terminal_id),
            Msg::TerminalTick { session_id } => self.publish_terminals(&session_id),
            Msg::Read(message) => self.read_message(message),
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
        self.start_realtime();
        self.first_sidebar_read();
    }

    fn disconnected(&mut self, phase: ConnectionPhase) {
        self.stop_realtime();
        self.link = None;
        self.set_phase(phase);
    }

    fn set_phase(&mut self, phase: ConnectionPhase) {
        if self.phase == phase {
            return;
        }
        self.phase = phase.clone();
        self.emit(CoreEvent::ConnectionChanged { phase });
        self.saved_follows_phase();
    }

    pub(crate) const fn is_connected(&self) -> bool {
        matches!(self.phase, ConnectionPhase::Connected { .. })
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
            |context| ConnectionPhase::SignInRequired {
                base_url: context.base_url,
                server_name: context.server_name,
                mode: context.mode,
                methods: context.methods,
                reason: Some(reason.clone()),
            },
        );
        self.set_phase(phase);
    }

    fn start_realtime(&mut self) {
        if self.is_demo() {
            for id in self.open_ids() {
                self.request_hydration(&id);
                self.demo_link(&id, ConnectionState::Live);
            }
            return;
        }
        self.start_updates();
        for id in self.open_ids() {
            self.stream_input(&id, StreamInput::Start);
        }
    }

    fn resume_realtime(&mut self) {
        if self.is_demo() {
            self.start_realtime();
            return;
        }
        self.resume_updates();
        for id in self.open_ids() {
            self.stream_input(&id, StreamInput::Resume);
        }
    }

    fn stop_realtime(&mut self) {
        self.cancel_list_timers();
        self.list.folders.cancel_poll();
        abort_opt(&mut self.attention.timer);
        self.attention.tracker.reset();
        self.attention.rows.clear();
        self.stop_updates();
        let demo_was_live = self.is_demo() && self.is_connected();
        for id in self.open_ids() {
            self.stream_input(&id, StreamInput::Stop);
            if demo_was_live {
                self.demo_link(&id, ConnectionState::Stopped);
            }
            if let Some(driver) = self.drivers.get(&id) {
                driver.sync.close_stream();
            }
        }
        self.sessions.clear_live_sessions();
    }

    fn foreground(&mut self) {
        if !self.is_connected() {
            return;
        }
        self.resume_realtime();
        self.refresh_list();
        self.mark_viewed(core::read_state::SeenReason::Viewing);
    }

    fn client_event(&mut self, event: ClientEvent) {
        match event {
            ClientEvent::ConnectionChanged { connected } => {
                if !connected && self.is_connected() {
                    self.sign_in_lost(CoreError::from(SessionError::Unauthorized { reason: None }));
                }
            }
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
            } => self.expect_turn(&session_id, expectation),
            ClientEvent::TurnExpectationEnded {
                session_id,
                expectation,
            } => self.end_turn_expectation(&session_id, expectation),
            ClientEvent::ChangedFiles {
                session_id,
                environment_id,
                update,
            } => {
                if let Some(driver) = self.drivers.get(&session_id) {
                    let applied = driver
                        .sync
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
        let socket_live = matches!(self.updates.state(), ConnectionState::Live);
        if self.list.refresh.is_some() || !self.is_connected() || socket_live {
            return;
        }
        self.list.refresh = Some(self.host.post_after(
            INVENTORY_REFRESH_DELAY_MS,
            &self.tx,
            Msg::List(ListMsg::Refresh),
        ));
    }

    pub(crate) fn update_watch(&mut self) {
        if self.is_demo() || !self.is_connected() || self.watch_timer.is_some() {
            return;
        }
        self.watch_timer = Some(
            self.host
                .post_after(WATCH_COALESCE_MS, &self.tx, Msg::WatchDue),
        );
    }

    pub(crate) fn send_watch(&mut self) {
        abort_opt(&mut self.watch_timer);
        if self.is_demo() || !self.is_connected() {
            return;
        }
        let mut summaries = self.sessions.cached_summaries();
        summaries.sort_by(|left, right| {
            right
                .updated_at
                .cmp(&left.updated_at)
                .then_with(|| left.id.cmp(&right.id))
        });
        let open = self.drivers.keys().cloned();
        let known = summaries.into_iter().map(|summary| summary.id);
        let mut ids: Vec<String> = Vec::new();
        let mut seen: BTreeSet<String> = BTreeSet::new();
        for id in open.chain(known) {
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
            Ok(outputs) => self.run_updates_outputs(outputs),
            Err(error) => self.error(ErrorScope::SessionList, core_error(error)),
        }
    }

    fn start_updates(&mut self) {
        if self.transports.sockets.is_none() {
            return;
        }
        self.updates_input(UpdatesInput::Start);
        self.send_watch();
    }

    fn resume_updates(&mut self) {
        if self.transports.sockets.is_none() {
            return;
        }
        self.updates_input(UpdatesInput::Resume);
        self.send_watch();
    }

    fn stop_updates(&mut self) {
        abort_opt(&mut self.watch_timer);
        self.updates_input(UpdatesInput::Stop);
        abort_map(&mut self.updates_timers);
    }

    fn updates_input(&mut self, input: UpdatesInput) {
        let now = self.host.now_ms();
        let was_watching = !self.updates.watch().is_empty();
        let outputs = self.updates.handle(now, input);
        let removed_last = was_watching
            && self.updates.watch().is_empty()
            && outputs.iter().any(|output| {
                matches!(
                    output,
                    UpdatesOutput::Frame {
                        frame: UpdatesFrame::Removed { .. },
                    }
                )
            });
        self.run_updates_outputs(outputs);
        if removed_last {
            self.recheck_empty_watch(now);
        }
    }

    fn run_updates_outputs(&mut self, outputs: Vec<UpdatesOutput>) {
        for output in outputs {
            self.updates_output(output);
        }
    }

    pub(crate) fn updates_output(&mut self, output: UpdatesOutput) {
        match output {
            UpdatesOutput::Connect { attempt } => self.connect_socket(attempt),
            UpdatesOutput::Send { attempt, text } => {
                if let Some(outbox) = self
                    .socket
                    .as_ref()
                    .filter(|socket| socket.attempt == attempt)
                    .and_then(|socket| socket.outbox.as_ref())
                {
                    post(outbox, SocketMessage::Text(text));
                }
            }
            UpdatesOutput::Close {
                attempt,
                code,
                reason,
            } => {
                if let Some(socket) = self.socket.take() {
                    if socket.attempt == attempt {
                        if let Some(handle) = &socket.handle {
                            handle.close(code, reason);
                        }
                    } else {
                        self.socket = Some(socket);
                    }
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
                let sign_in = match &state {
                    ConnectionState::Failed { error } if error.requires_sign_in() => {
                        Some(CoreError::from(error.clone()))
                    }
                    _ => None,
                };
                self.emit(CoreEvent::UpdatesLinkChanged {
                    state: state.into(),
                });
                if let Some(reason) = sign_in {
                    self.sign_in_lost(reason);
                }
            }
            UpdatesOutput::Live { resumed, .. } => {
                if resumed {
                    self.refresh_list();
                    self.read_projects();
                    self.emit(CoreEvent::HostsChanged);
                }
            }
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
        let query: Vec<(&str, &str)> = slice_key
            .as_deref()
            .map(|key| vec![(omnigent_core::SLICE_KEY_QUERY, key)])
            .unwrap_or_default();
        let request = link
            .endpoint
            .request_with("GET", path, &[], "application/json", link.bearer.as_ref())
            .and_then(|mut request| {
                request.url = link.endpoint.websocket_url(path, &query)?;
                Ok(request)
            });
        let request = match request {
            Ok(request) => request,
            Err(error) => {
                let message = error.to_string();
                self.error(ErrorScope::SessionList, error.into());
                self.updates_input(UpdatesInput::ConnectFailed {
                    attempt,
                    error: omnigent_core::http::TransportError::Other { message },
                });
                return;
            }
        };
        let opened = self.host.open_socket(
            &self.tx,
            move |event| {
                Msg::Updates(match event {
                    SocketEvent::Opened => UpdatesInput::Opened { attempt },
                    SocketEvent::Message(message) => UpdatesInput::Message { attempt, message },
                    SocketEvent::Ended(end) => UpdatesInput::Ended { attempt, end },
                })
            },
            |sink| sockets.open_socket(request, sink),
            move |error| Msg::Updates(UpdatesInput::SendFailed { attempt, error }),
        );
        match opened {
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
                    .map(|row| Value::Object(row.into_raw()))
                    .collect();
                let decoded: Vec<SessionListItem> = raw
                    .iter()
                    .filter_map(|row| SessionListItem::from_value(row.clone()).ok())
                    .collect();
                if let Err(error) = self.sessions.apply_session_rows(raw) {
                    self.error(ErrorScope::SessionList, error.into());
                }
                self.sync_list_rows(&decoded);
                self.attention_rows(decoded);
            }
            UpdatesFrame::Removed { ids } => {
                self.sessions.remove_sessions(&ids);
                self.sync_removed(&ids);
                self.attention_removed(&ids);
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
        if self.demo_ticker.is_some() {
            return;
        }
        self.demo_ticker = Some(self.host.post_after(DEMO_TICK_MS, &self.tx, Msg::DemoTick));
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
                let labelled = row
                    .labels
                    .value()
                    .and_then(|labels| labels.get(MUTED_LABEL))
                    .is_some_and(|value| !value.is_empty());
                !labelled
                    && !self.read.is_muted(&row.id)
                    && !self.read.mutes_filing(
                        row.owner.value().map(String::as_str),
                        row.project_id.value().map(String::as_str),
                        row.labels
                            .value()
                            .and_then(|labels| labels.get(core::sessions::PROJECT_LABEL))
                            .map(String::as_str),
                    )
            })
            .cloned()
            .collect()
    }

    pub(crate) fn observe_attention(&mut self) {
        let view = self.view_context();
        let rows = self.audible_rows();
        let now = self.host.unix_ms();
        let notifications =
            self.attention
                .tracker
                .observe(&rows, &view, now, self.attention.can_notify);
        for notification in notifications {
            self.emit(CoreEvent::Notification {
                notification: notification.into(),
            });
        }
        self.schedule_attention(now);
        self.publish_badge();
    }

    pub(crate) fn publish_badge(&mut self) {
        let view = self.view_context();
        let rows = self.audible_rows();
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
        let view = self.view_context();
        let now = self.host.unix_ms();
        let notifications = self.attention.tracker.due(&view, now);
        for notification in notifications
            .into_iter()
            .filter(|notification| !self.read.is_muted(&notification.session_id))
        {
            self.emit(CoreEvent::Notification {
                notification: notification.into(),
            });
        }
        self.schedule_attention(now);
    }

    fn attention_rows(&mut self, rows: Vec<SessionListItem>) {
        for row in rows {
            self.attention.rows.insert(row.id.clone(), row);
        }
        self.observe_attention();
    }

    fn attention_removed(&mut self, ids: &[String]) {
        for id in ids {
            self.attention.rows.remove(id);
        }
        self.observe_attention();
    }
}
