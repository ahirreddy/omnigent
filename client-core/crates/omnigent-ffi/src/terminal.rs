//! Session terminals, terminal inventory driver, and interactive WebSocket attach driver.

use std::collections::BTreeMap;
use std::sync::Arc;

use futures::StreamExt;
use futures::channel::mpsc::{self, UnboundedReceiver, UnboundedSender};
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
use crate::host::WebSocketTransport;
use crate::macros::{
    debug_name, enum_from, export_impl, ffi_enums, ffi_records, map_vec, session_methods,
    struct_from, u64_of,
};
use crate::runtime::{AttachMsg, Sessions, SocketIo, abort_opt, post, socket_callbacks};

const TERMINAL_EVENTS: [&str; 4] = [
    "session.resource.created",
    "session.resource.deleted",
    "session.terminal.activity",
    "session.terminal_pending",
];

pub(crate) type TerminalView = (Vec<core::TerminalRow>, HarnessTerminal);

error_kind_map! {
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
    pub struct TerminalResource {
        id: String, session_id: Option<String>, terminal_name: String, session_key: String,
        running: Option<bool>, environment: Option<String>, direct_attach_url: Option<String>,
        is_agent_terminal: bool, display_label: String,
    }
    pub struct TerminalRow { terminal: TerminalResource, status: TerminalStatus }
}

ffi_enums! {
    [Clone, PartialEq, Eq, Hash]
    pub enum HarnessTerminal {
        NotTerminalFirst, StartingUp, Unavailable, Ready { terminal: TerminalResource },
    }
    pub enum TerminalAttachFailure {
        AuthenticationRequired { detail: String },
        AccessDenied { detail: String, read_only: bool },
        ServerError { reason: String },
        WrongReplica,
        ReconnectBudgetExhausted { last: CoreError, attempts: u32 },
        Unrecoverable { error: CoreError },
    }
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
    pre(r): { is_agent_terminal: r.is_agent_terminal(), display_label: r.display_label() },
});
struct_from!(core::TerminalRow => TerminalRow {
    same: [status], set(r): { terminal: r.resource.into() },
});
enum_from!(core::HarnessTerminal => HarnessTerminal {
    unit: [NotTerminalFirst, StartingUp, Unavailable],
    S::Ready { terminal } => Self::Ready { terminal: terminal.into() },
});
enum_from!(core::AttachFailure => TerminalAttachFailure {
    unit: [WrongReplica],
    S::AuthenticationRequired { detail } => Self::AuthenticationRequired { detail },
    S::AccessDenied { detail, read_only } => Self::AccessDenied { detail, read_only },
    S::ServerError { reason } => Self::ServerError { reason },
    S::ReconnectBudgetExhausted { last, attempts } => Self::ReconnectBudgetExhausted { last: last.into(), attempts },
    S::Unrecoverable(error) => Self::Unrecoverable { error: error.into() },
});
enum_from!(core::AttachState => TerminalAttachState {
    unit: [Idle, Connecting, Stopped],
    S::Attached { read_only } => Self::Attached { read_only },
    S::Reconnecting { reason, failures, delay_ms } => Self::Reconnecting { reason: reason.into(), failures, delay_ms },
    S::Closed { reason } => Self::Closed { reason },
    S::Failed { error } => Self::Failed {
        message: error.to_string(),
        requires_sign_in: error.requires_sign_in(),
        failure: error.into(),
    },
});

#[uniffi::export(with_foreign)]
pub trait TerminalAttachListener: Send + Sync {
    fn on_state(&self, state: TerminalAttachState);
    fn on_output(&self, bytes: Vec<u8>);
    fn on_reset_screen(&self);
    fn on_clipboard_write(&self, text: String);
    fn on_input_dropped(&self, byte_count: u64, reason: TerminalInputDropReason);
    fn on_notice(&self, message: String);
}

type TermMsg = AttachMsg<core::AttachInput>;

struct AttachLoop {
    machine: core::TerminalAttach<SplitMix64>,
    sessions: Arc<Sessions>,
    io: SocketIo,
    transport: Option<Arc<dyn WebSocketTransport>>,
    listener: Arc<dyn TerminalAttachListener>,
    session_id: String,
    terminal_id: String,
    tx: UnboundedSender<TermMsg>,
}

impl AttachLoop {
    async fn run(mut self, mut rx: UnboundedReceiver<TermMsg>) {
        while let Some(msg) = rx.next().await {
            match msg {
                AttachMsg::Input(input) => self.handle(input),
                AttachMsg::Shutdown => {
                    self.handle(core::AttachInput::Stop);
                    self.io.clear_timers();
                    return;
                }
            }
        }
    }

    fn handle(&mut self, input: core::AttachInput) {
        match &input {
            core::AttachInput::Ended { attempt, .. } => self.io.ended(*attempt),
            core::AttachInput::TimerFired { token } => self.io.fired(token.id),
            _ => {}
        }
        for output in self.machine.handle(self.io.host.now_ms(), input) {
            self.output(output);
        }
    }

    fn output(&mut self, output: core::AttachOutput) {
        use core::AttachOutput as O;
        match output {
            O::Connect { attempt, options } => self.connect(attempt, &options),
            O::Send { attempt, message } => self.io.send(attempt, message),
            O::Close {
                attempt,
                code,
                reason,
            } => self.io.close(attempt, code, reason),
            O::ScheduleTimer { token, delay_ms } => self.io.schedule(
                token.id,
                delay_ms,
                &self.tx,
                AttachMsg::Input(core::AttachInput::TimerFired { token }),
            ),
            O::CancelTimer { token } => self.io.cancel_timer(token.id),
            O::StateChanged { state } => self.listener.on_state(state.into()),
            O::ResetScreen => self.listener.on_reset_screen(),
            O::Output { bytes } => self.listener.on_output(bytes),
            O::TmuxReplies { .. } => {}
            O::ClipboardWrite { data } => match String::from_utf8(data) {
                Ok(text) => self.listener.on_clipboard_write(text),
                Err(e) => self
                    .listener
                    .on_notice(format!("a clipboard write was not UTF-8 text: {e}")),
            },
            O::UnknownFrame { frame_type, .. } => {
                self.listener
                    .on_notice(format!("unknown terminal frame {frame_type:?}"));
            }
            O::FrameRejected { error } => {
                self.listener
                    .on_notice(format!("unreadable terminal frame: {error}"));
            }
            O::InputDropped { len, reason } => self.listener.on_input_dropped(u64_of(len), reason),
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
        let req = match self.sessions.terminal_attach_request(
            &self.session_id,
            &self.terminal_id,
            options,
        ) {
            Ok(req) => req,
            Err(e) => {
                self.handle(failed(e.to_string()));
                return;
            }
        };
        let (on_ev, on_err) = socket_callbacks!(AttachMsg::Input, core::AttachInput, attempt);
        if let Err(error) = self.io.open(
            attempt,
            &self.tx,
            on_ev,
            |s| transport.open_socket(req, s),
            on_err,
        ) {
            self.handle(core::AttachInput::ConnectFailed { attempt, error });
        }
    }
}

#[derive(uniffi::Object)]
pub struct TerminalAttachDriver {
    tx: UnboundedSender<TermMsg>,
}

debug_name!(TerminalAttachDriver);

impl Drop for TerminalAttachDriver {
    fn drop(&mut self) {
        post(&self.tx, AttachMsg::Shutdown);
    }
}

export_impl!(TerminalAttachDriver {
    fn start() -> () => |this| post(&this.tx, AttachMsg::Input(core::AttachInput::Start));
    fn stop() -> () => |this| post(&this.tx, AttachMsg::Input(core::AttachInput::Stop));
    fn foreground() -> () => |this| post(&this.tx, AttachMsg::Input(core::AttachInput::Foreground));
    fn send_input(bytes: Vec<u8>) -> () => |this|
        post(&this.tx, AttachMsg::Input(core::AttachInput::Input { bytes }));
    fn resize(cols: u16, rows: u16) -> Result<(), CoreError> => |this| {
        let size = core::GridSize::new(cols, rows).ok_or_else(|| {
            CoreError::invalid_state(format!("{cols}x{rows} is not a usable terminal size"))
        })?;
        post(&this.tx, AttachMsg::Input(core::AttachInput::Resize { size }));
        Ok(())
    };
});

session_methods! {
    fwd declared_terminal_names(session_id: String = r) -> Option<Vec<String>>;
    fwd terminal_shell_activity(session_id: String = r, terminal_id: String = r) -> ShellActivity
        => err(terminal_error);
    post refresh_terminals(session_id: String) => Msg::RefreshTerminals(session_id);
    async fn list_terminals(session_id: String) -> Vec<TerminalResource> => raw |this| {
        let terminals = this.sessions().list_terminals(&session_id).await.map_err(terminal_error)?;
        this.post(Msg::TerminalsLoaded(session_id, terminals.clone()));
        Ok(map_vec(terminals))
    };
    async fn create_terminal(session_id: String, terminal_name: String) -> TerminalResource => raw |this| {
        let create = core::CreateTerminal::new_shell(terminal_name, this.inner.entropy()?.seed()?);
        let res = this.sessions().create_terminal(&session_id, &create).await.map_err(terminal_error)?;
        this.post(Msg::TerminalUpserted(session_id, res.clone()));
        Ok(res.into())
    };
    async fn delete_terminal(session_id: String, terminal_id: String) -> bool => raw |this| {
        let outcome = this.sessions().delete_terminal(&session_id, &terminal_id).await.map_err(terminal_error)?;
        this.post(Msg::TerminalRemoved(session_id, terminal_id));
        Ok(outcome == core::DeleteOutcome::Deleted)
    };
    fn terminal_attach(
        session_id: String, terminal_id: String, permission_level: Option<i64>,
        host_id: Option<String>, listener: Arc<dyn TerminalAttachListener>,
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
            io: SocketIo::new(host.clone()),
            transport: this.inner.sockets.clone(),
            listener, session_id, terminal_id, tx: tx.clone(),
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
            .is_some_and(|s| s.terminal_first);
        let Some(driver) = self.drivers.get_mut(session_id) else {
            return;
        };
        let mut labels = BTreeMap::new();
        if terminal_first {
            labels.insert(
                core::TERMINAL_UI_LABEL.to_owned(),
                core::TERMINAL_UI_VALUE.to_owned(),
            );
        }
        let pending = driver
            .sync
            .published()
            .and_then(|p| p.event_state.terminal_pending)
            .unwrap_or(false);
        let view = (
            driver.terminals.rows(now),
            driver.terminals.harness_terminal(&labels, pending).into(),
        );
        abort_opt(&mut driver.terminal_tick);
        if let Some(expiry) = driver.terminals.next_activity_expiry(now) {
            driver.terminal_tick = Some(self.host.post_after(
                expiry.saturating_sub(now),
                &self.tx,
                Msg::TerminalTick(session_id.to_owned()),
            ));
        }
        if driver.terminal_view.as_ref() != Some(&view) {
            driver.terminal_view = Some(view.clone());
            self.emit(CoreEvent::TerminalsChanged {
                session_id: session_id.to_owned(),
                terminals: map_vec(view.0),
                harness: view.1,
            });
        }
    }

    pub(crate) fn refresh_terminals(&self, session_id: &str) {
        if !self.is_connected() || self.is_demo() {
            return;
        }
        let id = session_id.to_owned();
        self.spawn_msg(move |sessions| async move {
            let res = sessions.list_terminals(&id).await;
            Msg::TerminalsListed(id, res)
        });
    }

    pub(crate) fn terminals_listed(
        &mut self,
        session_id: &str,
        result: Result<Vec<core::TerminalResource>, core::TerminalError>,
    ) {
        match result {
            Ok(list) => self.update_terminals(session_id, |t| t.apply_snapshot(list)),
            Err(error) => self.session_error(session_id, terminal_error(error)),
        }
    }

    pub(crate) fn update_terminals(
        &mut self,
        session_id: &str,
        f: impl FnOnce(&mut core::TerminalInventory),
    ) {
        if let Some(driver) = self.drivers.get_mut(session_id) {
            f(&mut driver.terminals);
            self.publish_terminals(session_id);
        }
    }

    pub(crate) fn terminals_after_hydration(&mut self, session_id: &str) {
        self.publish_terminals(session_id);
        if self
            .sessions
            .cached_summary(session_id)
            .is_some_and(|s| s.terminal_first)
        {
            self.refresh_terminals(session_id);
        }
    }
}

#[cfg(test)]
#[path = "terminal_tests.rs"]
mod tests;
