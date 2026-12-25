//! Session terminals, terminal inventory driver, and interactive WebSocket attach driver.

use std::collections::{BTreeMap, HashMap};
use std::sync::Arc;

use futures::StreamExt;
use futures::channel::mpsc::{self, UnboundedReceiver, UnboundedSender};
use futures::future::AbortHandle;
use omnigent_core::realtime::{AttemptId, SplitMix64};
use omnigent_core::terminal as core;
pub use omnigent_core::terminal::{
    ClosedReason as TerminalClosedReason, DropReason as TerminalInputDropReason, ShellActivity,
    TerminalStatus, can_type as terminal_can_type,
};
use omnigent_protocol::ServerStreamEvent;

use crate::client::ClientCore;
use crate::engine::{Engine, Msg};
use crate::errors::{CoreError, error_kind_map};
use crate::events::CoreEvent;
use crate::host::{SocketEvent, WebSocketHandle, WebSocketTransport};
use crate::macros::{
    debug_name, export_fns, export_impl, ffi_enums, ffi_records, map_vec, session_methods,
    struct_from,
};
use crate::runtime::{Host, Sessions, abort_map, abort_opt, post};

const TERMINAL_EVENTS: [&str; 4] = [
    "session.resource.created",
    "session.resource.deleted",
    "session.terminal.activity",
    "session.terminal_pending",
];

pub(crate) type TerminalView = (Vec<core::TerminalRow>, HarnessTerminal);

error_kind_map! {
    /// `TerminalError` variants.
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, uniffi::Enum)]
    pub enum TerminalErrorKind => terminal_kind(&core::TerminalError) {
        NotConnected, InvalidIdentifier { .. }, InvalidRequest { .. }, Unauthorized { .. },
        Forbidden { .. }, NotFound { .. }, RunnerUnavailable { .. }, Rejected { .. },
        Redirected { .. }, HttpStatus { .. }, Transport(_), MalformedResponse { .. },
    }
}

pub(crate) fn terminal_error(error: core::TerminalError) -> CoreError {
    CoreError::Terminal {
        kind: terminal_kind(&error),
        requires_sign_in: error.requires_sign_in(),
        message: error.to_string(),
    }
}

ffi_records! {
    /// One terminal resource of a session.
    pub struct TerminalResource {
        id: String, session_id: Option<String>, terminal_name: String, session_key: String,
        running: Option<bool>, environment: Option<String>, direct_attach_url: Option<String>,
        is_agent_terminal: bool, display_label: String,
    }
    /// One row of a session's terminal list.
    pub struct TerminalRow { terminal: TerminalResource, status: TerminalStatus }
}

ffi_enums! {
    /// What the session's Terminal view can show.
    [Clone, PartialEq, Eq, Hash]
    pub enum HarnessTerminal {
        NotTerminalFirst, StartingUp, Unavailable, Ready { terminal: TerminalResource },
    }
    /// Fatal failure stopping a terminal attach until restarted.
    pub enum TerminalAttachFailure {
        AuthenticationRequired { detail: String },
        AccessDenied { detail: String, read_only: bool },
        ServerError { reason: String },
        WrongReplica,
        ReconnectBudgetExhausted { last: CoreError, attempts: u32 },
        Unrecoverable { error: CoreError },
    }
    /// User-visible terminal attach state.
    pub enum TerminalAttachState {
        Idle, Connecting, Attached { read_only: bool },
        Reconnecting { reason: CoreError, failures: u32, delay_ms: u64 },
        Closed { reason: TerminalClosedReason },
        Stopped,
        Failed { failure: TerminalAttachFailure, message: String, requires_sign_in: bool },
    }
}

struct_from!(core::TerminalResource => TerminalResource {
    same: [id, session_id, terminal_name, session_key, running, environment, direct_attach_url],
    pre(resource): {
        is_agent_terminal: resource.is_agent_terminal(),
        display_label: resource.display_label(),
    },
});

impl From<core::TerminalRow> for TerminalRow {
    fn from(row: core::TerminalRow) -> Self {
        Self {
            terminal: row.resource.into(),
            status: row.status,
        }
    }
}

impl From<core::HarnessTerminal> for HarnessTerminal {
    fn from(harness: core::HarnessTerminal) -> Self {
        match harness {
            core::HarnessTerminal::NotTerminalFirst => Self::NotTerminalFirst,
            core::HarnessTerminal::StartingUp => Self::StartingUp,
            core::HarnessTerminal::Unavailable => Self::Unavailable,
            core::HarnessTerminal::Ready { terminal } => Self::Ready {
                terminal: terminal.into(),
            },
        }
    }
}

impl From<core::AttachState> for TerminalAttachState {
    fn from(state: core::AttachState) -> Self {
        match state {
            core::AttachState::Idle => Self::Idle,
            core::AttachState::Connecting => Self::Connecting,
            core::AttachState::Attached { read_only } => Self::Attached { read_only },
            core::AttachState::Reconnecting {
                reason,
                failures,
                delay_ms,
            } => Self::Reconnecting {
                reason: reason.into(),
                failures,
                delay_ms,
            },
            core::AttachState::Closed { reason } => Self::Closed { reason },
            core::AttachState::Stopped => Self::Stopped,
            core::AttachState::Failed { error } => Self::Failed {
                message: error.to_string(),
                requires_sign_in: error.requires_sign_in(),
                failure: match error {
                    core::AttachFailure::AuthenticationRequired { detail } => {
                        TerminalAttachFailure::AuthenticationRequired { detail }
                    }
                    core::AttachFailure::AccessDenied { detail, read_only } => {
                        TerminalAttachFailure::AccessDenied { detail, read_only }
                    }
                    core::AttachFailure::ServerError { reason } => {
                        TerminalAttachFailure::ServerError { reason }
                    }
                    core::AttachFailure::WrongReplica => TerminalAttachFailure::WrongReplica,
                    core::AttachFailure::ReconnectBudgetExhausted { last, attempts } => {
                        TerminalAttachFailure::ReconnectBudgetExhausted {
                            last: last.into(),
                            attempts,
                        }
                    }
                    core::AttachFailure::Unrecoverable(error) => {
                        TerminalAttachFailure::Unrecoverable {
                            error: error.into(),
                        }
                    }
                },
            },
        }
    }
}

fn harness_of(
    inventory: &core::TerminalInventory,
    terminal_first: bool,
    terminal_pending: bool,
) -> HarnessTerminal {
    let mut labels = BTreeMap::new();
    if terminal_first {
        labels.insert(
            core::TERMINAL_UI_LABEL.to_owned(),
            core::TERMINAL_UI_VALUE.to_owned(),
        );
    }
    inventory.harness_terminal(&labels, terminal_pending).into()
}

export_fns! {
    /// Returns whether session `labels` mark a terminal-first session.
    #[allow(
        clippy::implicit_hasher,
        reason = "UniFFI maps records to HashMap with the default hasher"
    )]
    fn is_terminal_first(labels: HashMap<String, String>) -> bool
        => core::is_terminal_first(&labels.into_iter().collect());
}

/// Receives one terminal attach's state, output, and notices in order.
#[uniffi::export(with_foreign)]
pub trait TerminalAttachListener: Send + Sync {
    /// Delivers updated attach state.
    fn on_state(&self, state: TerminalAttachState);
    /// Delivers raw pane output bytes.
    fn on_output(&self, bytes: Vec<u8>);
    /// Clears the terminal screen before reseeded reattach output.
    fn on_reset_screen(&self);
    /// Offers tmux clipboard text to the local clipboard.
    fn on_clipboard_write(&self, text: String);
    /// Reports dropped terminal input and why.
    fn on_input_dropped(&self, byte_count: u64, reason: TerminalInputDropReason);
    /// Delivers a non-fatal protocol or decoding notice.
    fn on_notice(&self, message: String);
}

enum AttachMsg {
    Input(core::AttachInput),
    Shutdown,
}

struct AttachSocket {
    handle: Arc<dyn WebSocketHandle>,
    outbox: UnboundedSender<omnigent_core::realtime::SocketMessage>,
}

struct AttachLoop {
    machine: core::TerminalAttach<SplitMix64>,
    sessions: Arc<Sessions>,
    host: Host,
    transport: Option<Arc<dyn WebSocketTransport>>,
    listener: Arc<dyn TerminalAttachListener>,
    session_id: String,
    terminal_id: String,
    tx: UnboundedSender<AttachMsg>,
    sockets: HashMap<AttemptId, AttachSocket>,
    timers: HashMap<u64, AbortHandle>,
}

impl AttachLoop {
    async fn run(mut self, mut rx: UnboundedReceiver<AttachMsg>) {
        while let Some(message) = rx.next().await {
            match message {
                AttachMsg::Input(input) => self.handle(input),
                AttachMsg::Shutdown => {
                    self.handle(core::AttachInput::Stop);
                    abort_map(&mut self.timers);
                    return;
                }
            }
        }
    }

    fn handle(&mut self, input: core::AttachInput) {
        match &input {
            core::AttachInput::Ended { attempt, .. } => {
                self.sockets.remove(attempt);
            }
            core::AttachInput::TimerFired { token } => {
                self.timers.remove(&token.id);
            }
            _ => {}
        }
        for output in self.machine.handle(self.host.now_ms(), input) {
            self.output(output);
        }
    }

    fn output(&mut self, output: core::AttachOutput) {
        use core::AttachOutput as O;
        match output {
            O::Connect { attempt, options } => self.connect(attempt, &options),
            O::Send { attempt, message } => {
                if let Some(socket) = self.sockets.get(&attempt) {
                    post(&socket.outbox, message);
                }
            }
            O::Close {
                attempt,
                code,
                reason,
            } => {
                if let Some(socket) = self.sockets.remove(&attempt) {
                    socket.handle.close(code, reason);
                }
            }
            O::ScheduleTimer { token, delay_ms } => {
                let timer = self.host.post_after(
                    delay_ms,
                    &self.tx,
                    AttachMsg::Input(core::AttachInput::TimerFired { token }),
                );
                self.timers.insert(token.id, timer);
            }
            O::CancelTimer { token } => {
                if let Some(timer) = self.timers.remove(&token.id) {
                    timer.abort();
                }
            }
            O::StateChanged { state } => self.listener.on_state(state.into()),
            O::ResetScreen => self.listener.on_reset_screen(),
            O::Output { bytes } => self.listener.on_output(bytes),
            O::TmuxReplies { .. } => {}
            O::ClipboardWrite { data } => match String::from_utf8(data) {
                Ok(text) => self.listener.on_clipboard_write(text),
                Err(error) => self
                    .listener
                    .on_notice(format!("a clipboard write was not UTF-8 text: {error}")),
            },
            O::UnknownFrame { frame_type, .. } => {
                self.listener
                    .on_notice(format!("unknown terminal frame {frame_type:?}"));
            }
            O::FrameRejected { error } => {
                self.listener
                    .on_notice(format!("unreadable terminal frame: {error}"));
            }
            O::InputDropped { len, reason } => self
                .listener
                .on_input_dropped(u64::try_from(len).unwrap_or(u64::MAX), reason),
        }
    }

    fn connect(&mut self, attempt: AttemptId, options: &core::AttachOptions) {
        let failed = |message: String| core::AttachInput::ConnectFailed {
            attempt,
            error: omnigent_core::http::TransportError::Other { message },
        };
        let Some(transport) = self.transport.clone() else {
            self.handle(failed(
                "terminals are not available in the offline demo".into(),
            ));
            return;
        };
        let request = match self.sessions.terminal_attach_request(
            &self.session_id,
            &self.terminal_id,
            options,
        ) {
            Ok(request) => request,
            Err(error) => {
                self.handle(failed(error.to_string()));
                return;
            }
        };
        let opened = self.host.open_socket(
            &self.tx,
            move |event| {
                AttachMsg::Input(match event {
                    SocketEvent::Opened => core::AttachInput::Opened { attempt },
                    SocketEvent::Message(message) => {
                        core::AttachInput::Message { attempt, message }
                    }
                    SocketEvent::Ended(end) => core::AttachInput::Ended { attempt, end },
                })
            },
            |sink| transport.open_socket(request, sink),
            move |error| AttachMsg::Input(core::AttachInput::SendFailed { attempt, error }),
        );
        match opened {
            Ok((handle, outbox)) => {
                self.sockets
                    .insert(attempt, AttachSocket { handle, outbox });
            }
            Err(error) => self.handle(core::AttachInput::ConnectFailed { attempt, error }),
        }
    }
}

/// Active terminal attach driver.
#[derive(uniffi::Object)]
pub struct TerminalAttachDriver {
    tx: UnboundedSender<AttachMsg>,
}

debug_name!(TerminalAttachDriver);

impl Drop for TerminalAttachDriver {
    fn drop(&mut self) {
        post(&self.tx, AttachMsg::Shutdown);
    }
}

export_impl!(TerminalAttachDriver {
    /// Starts or restarts attaching with a fresh reconnect budget.
    fn start() -> () => |this| post(&this.tx, AttachMsg::Input(core::AttachInput::Start));
    /// Detaches and closes the socket.
    fn stop() -> () => |this| post(&this.tx, AttachMsg::Input(core::AttachInput::Stop));
    /// Signals foreground visibility to redial immediately or reset reconnect budget.
    fn foreground() -> () => |this| post(&this.tx, AttachMsg::Input(core::AttachInput::Foreground));
    /// Sends encoded terminal input bytes.
    fn send_input(bytes: Vec<u8>) -> () => |this|
        post(&this.tx, AttachMsg::Input(core::AttachInput::Input { bytes }));
    /// Updates the terminal grid dimensions.
    fn resize(cols: u16, rows: u16) -> Result<(), CoreError> => |this| {
        let size = core::GridSize::new(cols, rows).ok_or_else(|| {
            CoreError::invalid_state(format!("{cols}x{rows} is not a usable terminal size"))
        })?;
        post(&this.tx, AttachMsg::Input(core::AttachInput::Resize { size }));
        Ok(())
    };
});

session_methods! {
    /// Lists declared terminal names for `session_id`'s agent.
    fwd declared_terminal_names(session_id: String = r) -> Option<Vec<String>>;
    /// Reads active shell jobs for `terminal_id` before closing.
    fwd terminal_shell_activity(session_id: String = r, terminal_id: String = r) -> ShellActivity
        => err(terminal_error);
    /// Refreshes `session_id`'s terminals in the background.
    post refresh_terminals(session_id: String) => Msg::RefreshTerminals { session_id };
    /// Lists every terminal of `session_id` and updates an open session's inventory.
    async fn list_terminals(session_id: String) -> Vec<TerminalResource> => raw |this| {
        let terminals = this.sessions().list_terminals(&session_id).await.map_err(terminal_error)?;
        this.post(Msg::TerminalsLoaded { session_id, terminals: terminals.clone() });
        Ok(map_vec(terminals))
    };
    /// Launches a declared terminal with a fresh session key.
    async fn create_terminal(session_id: String, terminal_name: String) -> TerminalResource => raw |this| {
        let mut seed = [0_u8; 8];
        for (slot, byte) in seed.iter_mut().zip(this.inner.random_bytes(8)?) {
            *slot = byte;
        }
        let create = core::CreateTerminal::new_shell(terminal_name, u64::from_le_bytes(seed));
        let resource = this.sessions().create_terminal(&session_id, &create).await.map_err(terminal_error)?;
        this.post(Msg::TerminalUpserted { session_id, terminal: resource.clone() });
        Ok(resource.into())
    };
    /// Closes a terminal; returns `false` if already gone.
    async fn delete_terminal(session_id: String, terminal_id: String) -> bool => raw |this| {
        let outcome = this.sessions().delete_terminal(&session_id, &terminal_id).await.map_err(terminal_error)?;
        this.post(Msg::TerminalRemoved { session_id, terminal_id });
        Ok(outcome == core::DeleteOutcome::Deleted)
    };
    /// Creates a terminal attach driver for `terminal_id` of `session_id`.
    fn terminal_attach(
        session_id: String,
        terminal_id: String,
        permission_level: Option<i64>,
        host_id: Option<String>,
        listener: Arc<dyn TerminalAttachListener>,
    ) -> Arc<TerminalAttachDriver> => raw |this| {
        let (tx, rx) = mpsc::unbounded();
        let host = this.inner.host.clone();
        let attach = AttachLoop {
            machine: core::TerminalAttach::new(
                core::AttachConfig::default(),
                core::attach_options(permission_level, host_id.as_deref()),
                SplitMix64::new(this.unix_ms()),
            ),
            sessions: Arc::clone(&this.inner.sessions),
            host: host.clone(),
            transport: this.inner.sockets.clone(),
            listener,
            session_id,
            terminal_id,
            tx: tx.clone(),
            sockets: HashMap::new(),
            timers: HashMap::new(),
        };
        host.spawn(attach.run(rx));
        Arc::new(TerminalAttachDriver { tx })
    };
}

impl Engine {
    pub(crate) fn terminal_event(&mut self, session_id: &str, event: &ServerStreamEvent) {
        if !TERMINAL_EVENTS.contains(&event.event_type()) {
            return;
        }
        let now = self.host.now_ms();
        let Some(driver) = self.drivers.get_mut(session_id) else {
            return;
        };
        match driver.terminals.apply_event(event, now) {
            Ok(_) => self.publish_terminals(session_id),
            Err(error) => {
                self.session_error(
                    session_id,
                    CoreError::Sync {
                        message: error.to_string(),
                    },
                );
                self.refresh_terminals(session_id);
            }
        }
    }

    pub(crate) fn publish_terminals(&mut self, session_id: &str) {
        let now = self.host.now_ms();
        let terminal_first = self
            .sessions
            .cached_summary(session_id)
            .is_some_and(|summary| summary.terminal_first);
        let Some(driver) = self.drivers.get_mut(session_id) else {
            return;
        };
        let rows = driver.terminals.rows(now);
        let harness = harness_of(
            &driver.terminals,
            terminal_first,
            driver.sync.with(|s| {
                s.published()
                    .and_then(|p| p.event_state.terminal_pending)
                    .unwrap_or(false)
            }),
        );
        abort_opt(&mut driver.terminal_tick);
        if let Some(expiry) = driver.terminals.next_activity_expiry(now) {
            driver.terminal_tick = Some(self.host.post_after(
                expiry.saturating_sub(now),
                &self.tx,
                Msg::TerminalTick {
                    session_id: session_id.to_owned(),
                },
            ));
        }
        let view = (rows, harness);
        if driver.terminal_view.as_ref() == Some(&view) {
            return;
        }
        driver.terminal_view = Some(view.clone());
        self.emit(CoreEvent::TerminalsChanged {
            session_id: session_id.to_owned(),
            terminals: map_vec(view.0),
            harness: view.1,
        });
    }

    pub(crate) fn refresh_terminals(&self, session_id: &str) {
        if !self.is_connected() || self.is_demo() {
            return;
        }
        let sessions = Arc::clone(&self.sessions);
        let tx = self.sender();
        let id = session_id.to_owned();
        self.host.spawn(async move {
            let result = sessions.list_terminals(&id).await;
            post(
                &tx,
                Msg::TerminalsListed {
                    session_id: id,
                    result,
                },
            );
        });
    }

    pub(crate) fn terminals_listed(
        &mut self,
        session_id: &str,
        result: Result<Vec<core::TerminalResource>, core::TerminalError>,
    ) {
        match result {
            Ok(terminals) => self.terminals_loaded(session_id, terminals),
            Err(error) => self.session_error(session_id, terminal_error(error)),
        }
    }

    pub(crate) fn terminals_loaded(
        &mut self,
        session_id: &str,
        terminals: Vec<core::TerminalResource>,
    ) {
        if let Some(driver) = self.drivers.get_mut(session_id) {
            driver.terminals.apply_snapshot(terminals);
            self.publish_terminals(session_id);
        }
    }

    pub(crate) fn terminal_upserted(&mut self, session_id: &str, terminal: core::TerminalResource) {
        if let Some(driver) = self.drivers.get_mut(session_id) {
            driver.terminals.upsert(terminal);
            self.publish_terminals(session_id);
        }
    }

    pub(crate) fn terminal_removed(&mut self, session_id: &str, terminal_id: &str) {
        if let Some(driver) = self.drivers.get_mut(session_id) {
            driver.terminals.remove(terminal_id);
            self.publish_terminals(session_id);
        }
    }

    pub(crate) fn terminals_after_hydration(&mut self, session_id: &str) {
        self.publish_terminals(session_id);
        let terminal_first = self
            .sessions
            .cached_summary(session_id)
            .is_some_and(|summary| summary.terminal_first);
        if terminal_first {
            self.refresh_terminals(session_id);
        }
    }
}

#[cfg(test)]
#[path = "terminal_tests.rs"]
mod tests;
