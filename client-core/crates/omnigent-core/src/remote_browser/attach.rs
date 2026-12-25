//! The remote browser attach state machine.

use omnigent_protocol::remote_browser::{
    AttachMode, ClientHello, ClientMessage, ControlOp, ControlReason, DialogReply, EditCommand,
    EditOp, HeaderError, Holder, HostError, HostMessage, ImeEvent, KeyEvent, KeyframeReason,
    MediaKind, MessageError, MobileEmulation, MouseEvent, MouseKind, NavCommand, Owner,
    PROTOCOL_VERSION, ResizeRequest, SettingsUpdate, StillKind, TabClosedReason, TouchEvent,
    Viewport, ViewportScope, decode_frame, features,
};

use super::codec::{VideoDrop, VideoFrame, VideoOutcome, VideoTrack};
use super::input::{
    DEFAULT_INTERVAL_MS, InputCoalescer, InputError, validate_edit, validate_ime, validate_key,
    validate_mouse, validate_nav, validate_touch, validate_viewport,
};
use super::state::TabState;
use crate::http::TransportError;
use crate::realtime::backoff::{JitterSource, Retry, RetryConfig, RetryDecision};
use crate::realtime::link::{AttemptId, LinkError};
use crate::realtime::{ConnectionFailure, SocketEnd, SocketMessage};
use crate::terminal::attach::{DEFAULT_MAX_RECONNECTS, DEFAULT_RETRY};
use crate::terminal::is_transport_close;

mod chrome;
use crate::macros::{pub_enums, pub_structs};
pub use chrome::{ChromePage, ChromeState, ChromeTabAction};

/// Close code for a normal close (detach, or a deliberate end).
pub const CLOSE_NORMAL: u16 = 1000;
/// Protocol violation.
pub const CLOSE_PROTOCOL_ERROR: u16 = 1002;
/// Unauthenticated or not authorized.
pub const CLOSE_POLICY_VIOLATION: u16 = 1008;
/// Frame too large.
pub const CLOSE_TOO_BIG: u16 = 1009;
/// The viewer stalled (try again later).
pub const CLOSE_TRY_AGAIN_LATER: u16 = 1013;
/// Wrong replica for the slice key.
pub const CLOSE_WRONG_REPLICA: u16 = 4400;
/// `mode=control` not permitted.
pub const CLOSE_CONTROL_NOT_PERMITTED: u16 = 4403;
/// Tab or session gone.
pub const CLOSE_TAB_GONE: u16 = 4404;
/// Protocol version unsupported.
pub const CLOSE_PROTOCOL_UNSUPPORTED: u16 = 4426;
/// Server-side relay failure.
pub const CLOSE_SERVER_ERROR: u16 = 4500;

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct AttachOptions { pub mode: AttachMode, pub slice_key: Option<String> }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct AttachConfig {
        pub retry: RetryConfig, pub max_reconnects: u32, pub ping_interval_ms: u64, pub silence_timeout_ms: u64, pub input_interval_ms: u64, pub client_name: String,
    }
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] pub struct TimerToken { pub kind: TimerKind, pub id: u64 }
    #[derive(Debug, Clone, PartialEq)] pub struct ViewportRequest { pub viewport: Viewport, pub mobile: MobileEmulation }
}

impl Default for AttachConfig {
    fn default() -> Self {
        Self {
            retry: DEFAULT_RETRY,
            max_reconnects: DEFAULT_MAX_RECONNECTS,
            ping_interval_ms: 10_000,
            silence_timeout_ms: 30_000,
            input_interval_ms: DEFAULT_INTERVAL_MS,
            client_name: concat!("omnigent-core/", env!("CARGO_PKG_VERSION")).to_owned(),
        }
    }
}

pub_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] pub enum TimerKind { Reconnect, Ping, Watchdog, InputFlush }
    #[derive(Debug, Clone, PartialEq, Eq)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum), uniffi(name = "RemoteBrowserClosedReason"))] pub enum ClosedReason {
        TabEnded { reason: Option<TabClosedReason>, detail: String }, ServerClosed { code: u16, reason: String }
    }
    #[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)] pub enum AttachFailure {
        #[error("sign in again to view this browser tab: {detail}")] AuthenticationRequired { detail: String },
        #[error("not allowed to attach to this browser tab in {mode} mode: {detail}")] AccessDenied { detail: String, mode: AttachMode },
        #[error("the server could not attach the browser tab: {reason}")] ServerError { reason: String },
        #[error("no server replica could reach this browser tab's host")] WrongReplica,
        #[error("the browser host speaks an unsupported protocol: {detail}")] ProtocolUnsupported { detail: String },
        #[error("the browser connection broke the protocol (close {code}): {reason}")] ProtocolViolation { code: u16, reason: String },
        #[error("lost the browser connection after {attempts} reconnect attempts: {last}")] ReconnectBudgetExhausted { last: LinkError, attempts: u32 },
        #[error("{0}")] Unrecoverable(LinkError)
    }
    #[derive(Debug, Clone, PartialEq, Eq)] pub enum ConnectionState {
        Idle, Connecting, Attached { mode: AttachMode }, Reconnecting { reason: LinkError, failures: u32, delay_ms: u64 },
        Closed { reason: ClosedReason }, Stopped, Failed { error: AttachFailure }
    }
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] pub enum InputKind { Mouse, Key, Ime, Nav, Resize, DialogReply, Control, Settings, Still, Edit, Touch, MobileEmulation }
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] pub enum DropReason { NotAttached, ReadOnly, NotInControl, Unsupported }
    #[derive(Debug, Clone, PartialEq)] pub enum Notice {
        ChromeNotice(String), UnknownMessage { message_type: String }, MalformedMessage(MessageError), MalformedFrame(HeaderError),
        UnknownMediaKind { kind: u8 }, VideoDropped(VideoDrop), HostError(HostError), InputDropped { input: InputKind, reason: DropReason }, InvalidInput(InputError)
    }
    #[derive(Debug, Clone, PartialEq)] pub enum AttachInput {
        ChromeTab(ChromeTabAction), Start, Stop, Foreground, SetVisible { visible: bool }, RequestKeyframe { reason: KeyframeReason },
        RequestStill { kind: StillKind }, Mouse(MouseEvent), Key(KeyEvent), Ime(ImeEvent), Nav(NavCommand), Resize(Viewport),
        SetViewport(Option<ViewportRequest>), Edit(EditCommand), Touch(TouchEvent), DialogReply(DialogReply), TakeControl, ReleaseControl,
        UpdateSettings(SettingsUpdate), ConnectFailed { attempt: AttemptId, error: TransportError }, Opened { attempt: AttemptId },
        Message { attempt: AttemptId, message: SocketMessage }, Ended { attempt: AttemptId, end: SocketEnd },
        SendFailed { attempt: AttemptId, error: TransportError }, TimerFired { token: TimerToken }
    }
    #[derive(Debug, Clone, PartialEq)] pub enum AttachOutput {
        Connect { attempt: AttemptId, options: AttachOptions }, Send { attempt: AttemptId, message: SocketMessage },
        Close { attempt: AttemptId, code: u16, reason: String }, ScheduleTimer { token: TimerToken, delay_ms: u64 },
        CancelTimer { token: TimerToken }, ConnectionChanged { state: ConnectionState }, TabChanged, Video(VideoFrame),
        ChromeFrame { width: u32, height: u32, jpeg: Vec<u8> }, Still { kind: StillKind, pts_us: u64, jpeg: Vec<u8> },
        Clipboard { op: EditOp, text: String }, TabEnded { reason: Option<TabClosedReason> }, Notice(Notice)
    }
}

impl AttachFailure {
    /// Whether the user must sign in again.
    #[must_use]
    pub const fn requires_sign_in(&self) -> bool {
        matches!(self, Self::AuthenticationRequired { .. })
            || matches!(self, Self::Unrecoverable(error) if error.requires_sign_in())
    }
}

pub_structs! {
    #[derive(Debug, Clone)] struct Attempt { id: AttemptId, opened_at_ms: Option<u64>, hello: bool, last_inbound_ms: u64, chrome_sequence: Option<u64> }
    /// Pure state machine for one remote browser attach. See the [module docs](self).
    #[allow(clippy::struct_excessive_bools, reason = "independent connection flags, each with its own transitions")]
    #[derive(Debug, Clone)] pub struct RemoteBrowserAttach<J> {
        config: AttachConfig, options: AttachOptions, keyless: bool, jitter: J, next_attempt: u64,
        next_timer: u64, retry: Retry, state: ConnectionState, attempt: Option<Attempt>,
        reconnect_timer: Option<TimerToken>, ping_timer: Option<TimerToken>,
        watchdog_timer: Option<TimerToken>, input_timer: Option<TimerToken>, next_nonce: u64,
        tab: TabState, chrome: Option<ChromeState>, video: VideoTrack, coalescer: InputCoalescer,
        visible: bool, wants_control: bool, take_awaiting_hello: bool, stats_wanted: bool,
        desired_viewport: Option<ViewportRequest>, sent_viewport: Option<ResizeRequest>,
        restore_viewport: Option<Viewport>, mobile_unsupported_reported: bool,
    }
}

pub_enums! {
    enum Loss { Retry(LinkError), Fail(AttachFailure), Close(ClosedReason), Keyless(LinkError) }
}

impl<J: JitterSource> RemoteBrowserAttach<J> {
    /// An idle machine for an attach with `options`.
    pub fn new(config: AttachConfig, options: AttachOptions, jitter: J) -> Self {
        Self {
            retry: Retry::new(config.retry),
            coalescer: InputCoalescer::new(config.input_interval_ms),
            config,
            options,
            keyless: false,
            jitter,
            next_attempt: 0,
            next_timer: 0,
            state: ConnectionState::Idle,
            attempt: None,
            reconnect_timer: None,
            ping_timer: None,
            watchdog_timer: None,
            input_timer: None,
            next_nonce: 0,
            tab: TabState::default(),
            chrome: None,
            video: VideoTrack::new(),
            visible: true,
            wants_control: false,
            take_awaiting_hello: false,
            stats_wanted: false,
            desired_viewport: None,
            sent_viewport: None,
            restore_viewport: None,
            mobile_unsupported_reported: false,
        }
    }

    /// The connection state.
    pub const fn connection(&self) -> &ConnectionState {
        &self.state
    }

    /// The session's pages on a Chrome connection.
    pub const fn chrome(&self) -> Option<&ChromeState> {
        self.chrome.as_ref()
    }

    /// The tab state.
    pub const fn tab(&self) -> &TabState {
        &self.tab
    }

    /// The attempt in flight, if any.
    pub fn current_attempt(&self) -> Option<AttemptId> {
        self.attempt.as_ref().map(|attempt| attempt.id)
    }

    /// Whether the user asked for control and has not handed it back.
    pub const fn wants_control(&self) -> bool {
        self.wants_control
    }

    /// Applies one input at `now_ms` and returns the work it causes, in order.
    pub fn handle(&mut self, now_ms: u64, input: AttachInput) -> Vec<AttachOutput> {
        let mut out = Vec::new();
        match input {
            AttachInput::ChromeTab(action) => self.chrome_action(now_ms, action, &mut out),
            AttachInput::Start => self.start(&mut out),
            AttachInput::Stop => self.stop(&mut out),
            AttachInput::Foreground => self.foreground(&mut out),
            AttachInput::SetVisible { visible } => self.set_visible(visible, &mut out),
            AttachInput::RequestKeyframe { .. }
            | AttachInput::RequestStill { .. }
            | AttachInput::TakeControl
            | AttachInput::ReleaseControl
            | AttachInput::UpdateSettings(_)
                if self.chrome.is_some() => {}
            AttachInput::RequestKeyframe { reason } => {
                self.send_if_attached(&ClientMessage::KeyframeRequest { reason }, &mut out);
            }
            AttachInput::RequestStill { kind } => match self.gate(false) {
                Ok(_) | Err(DropReason::ReadOnly | DropReason::NotInControl) => {
                    self.send_if_attached(&ClientMessage::StillRequest { kind }, &mut out);
                }
                Err(reason) => out.push(dropped(InputKind::Still, reason)),
            },
            AttachInput::Mouse(event) => self.mouse(now_ms, event, &mut out),
            input @ (AttachInput::Key(_)
            | AttachInput::Ime(_)
            | AttachInput::Nav(_)
            | AttachInput::Resize(_)
            | AttachInput::DialogReply(_)
            | AttachInput::Edit(_)
            | AttachInput::Touch(_)) => self.discrete_input(now_ms, input, &mut out),
            AttachInput::SetViewport(request) => self.set_viewport(now_ms, request, &mut out),
            AttachInput::TakeControl => self.take_control(&mut out),
            AttachInput::ReleaseControl => self.release_control(now_ms, &mut out),
            AttachInput::UpdateSettings(update) => self.update_settings(update, &mut out),
            AttachInput::ConnectFailed { attempt, error } if self.is_current(attempt) => {
                self.lose(
                    now_ms,
                    connection_loss(ConnectionFailure::Transport(error)),
                    false,
                    &mut out,
                );
            }
            AttachInput::Opened { attempt } if self.is_current(attempt) => {
                self.opened(now_ms, &mut out);
            }
            AttachInput::Message { attempt, message } if self.is_current(attempt) => {
                self.message(now_ms, message, &mut out);
            }
            AttachInput::Ended { attempt, end } if self.is_current(attempt) => {
                let loss = self.classify_end(end);
                self.lose(now_ms, loss, false, &mut out);
            }
            AttachInput::SendFailed { attempt, error } if self.is_current(attempt) => {
                self.lose(
                    now_ms,
                    Loss::Retry(LinkError::SendFailed(error)),
                    true,
                    &mut out,
                );
            }
            AttachInput::TimerFired { token } => self.timer(now_ms, token, &mut out),
            _ => {}
        }
        out
    }

    fn set_visible(&mut self, visible: bool, out: &mut Vec<AttachOutput>) {
        let changed = self.visible != visible;
        self.visible = visible;
        if self.chrome.is_none() {
            self.send_if_attached(&ClientMessage::Visibility { visible }, out);
        } else if changed {
            // A Chrome socket streams continuously until the viewer disconnects.
            if visible {
                self.start(out);
            } else {
                self.stop(out);
            }
        }
    }

    fn set_viewport(
        &mut self,
        now_ms: u64,
        request: Option<ViewportRequest>,
        out: &mut Vec<AttachOutput>,
    ) {
        if let Some(Err(error)) = request
            .as_ref()
            .map(|request| validate_viewport(&request.viewport))
        {
            out.push(AttachOutput::Notice(Notice::InvalidInput(error)));
        } else {
            self.desired_viewport = request;
            self.sync_viewport(now_ms, out);
        }
    }

    fn is_current(&self, attempt: AttemptId) -> bool {
        self.current_attempt() == Some(attempt)
    }

    const fn is_running(&self) -> bool {
        matches!(
            self.state,
            ConnectionState::Connecting
                | ConnectionState::Attached { .. }
                | ConnectionState::Reconnecting { .. }
        )
    }

    fn mode(&self) -> AttachMode {
        self.tab
            .mode
            .clone()
            .unwrap_or_else(|| self.options.mode.clone())
    }

    const fn timer_token(&mut self, kind: TimerKind) -> TimerToken {
        self.next_timer += 1;
        TimerToken {
            kind,
            id: self.next_timer,
        }
    }

    fn schedule(
        &mut self,
        kind: TimerKind,
        delay_ms: u64,
        out: &mut Vec<AttachOutput>,
    ) -> TimerToken {
        let token = self.timer_token(kind);
        out.push(AttachOutput::ScheduleTimer { token, delay_ms });
        token
    }

    fn start(&mut self, out: &mut Vec<AttachOutput>) {
        if self.is_running() || (self.chrome.is_some() && !self.visible) {
            return;
        }
        self.retry.reset();
        self.keyless = false;
        self.set_state(ConnectionState::Connecting, out);
        self.connect(out);
    }

    fn stop(&mut self, out: &mut Vec<AttachOutput>) {
        self.take_awaiting_hello = false;
        self.end_attempt(Some("client detached"), out);
        if let Some(token) = self.reconnect_timer.take() {
            out.push(AttachOutput::CancelTimer { token });
        }
        self.set_state(ConnectionState::Stopped, out);
    }

    fn foreground(&mut self, out: &mut Vec<AttachOutput>) {
        match &self.state {
            ConnectionState::Reconnecting { .. } => {
                if let Some(token) = self.reconnect_timer.take() {
                    out.push(AttachOutput::CancelTimer { token });
                    self.connect(out);
                }
            }
            ConnectionState::Failed {
                error: AttachFailure::ReconnectBudgetExhausted { .. },
            } => self.start(out),
            _ => {}
        }
    }

    fn connect(&mut self, out: &mut Vec<AttachOutput>) {
        self.next_attempt += 1;
        let id = AttemptId(self.next_attempt);
        self.attempt = Some(Attempt {
            id,
            opened_at_ms: None,
            hello: false,
            last_inbound_ms: 0,
            chrome_sequence: None,
        });
        let mut options = self.options.clone();
        if self.keyless {
            options.slice_key = None;
        }
        out.push(AttachOutput::Connect {
            attempt: id,
            options,
        });
    }

    fn open_attempt(&self) -> Option<AttemptId> {
        self.attempt
            .as_ref()
            .filter(|attempt| attempt.opened_at_ms.is_some())
            .map(|attempt| attempt.id)
    }

    fn gate(&self, needs_holder: bool) -> Result<AttemptId, DropReason> {
        let attempt = self
            .attempt
            .as_ref()
            .filter(|attempt| attempt.hello)
            .ok_or(DropReason::NotAttached)?;
        if self.mode() == AttachMode::View {
            return Err(DropReason::ReadOnly);
        }
        if needs_holder && !self.tab.holds_control() {
            return Err(DropReason::NotInControl);
        }
        Ok(attempt.id)
    }

    fn send_if_attached(&self, message: &ClientMessage, out: &mut Vec<AttachOutput>) {
        if let Some(attempt) = self.attempt.as_ref().filter(|attempt| attempt.hello) {
            send(attempt.id, message, out);
        }
    }

    fn flush_input(&mut self, now_ms: u64, attempt: AttemptId, out: &mut Vec<AttachOutput>) {
        if let Some(pending) = self.coalescer.flush(now_ms) {
            self.send_input(attempt, &ClientMessage::Mouse(pending), out);
        }
    }

    fn send_input(&self, attempt: AttemptId, message: &ClientMessage, out: &mut Vec<AttachOutput>) {
        if self.chrome.is_some() {
            chrome::send_input(attempt, message, out);
        } else {
            send(attempt, message, out);
        }
    }

    fn mouse(&mut self, now_ms: u64, event: MouseEvent, out: &mut Vec<AttachOutput>) {
        if let Err(error) = validate_mouse(&event) {
            out.push(AttachOutput::Notice(Notice::InvalidInput(error)));
            return;
        }
        let attempt = match self.gate(true) {
            Ok(attempt) => attempt,
            Err(reason) => {
                // Moves and wheel ticks arrive by the hundred; only discrete events are reported.
                if !matches!(event.kind, MouseKind::Move | MouseKind::Wheel) {
                    out.push(dropped(InputKind::Mouse, reason));
                }
                return;
            }
        };
        let coalesced = self.coalescer.mouse(now_ms, event);
        for event in coalesced.send {
            self.send_input(attempt, &ClientMessage::Mouse(event), out);
        }
        if let Some(delay_ms) = coalesced.arm_timer_ms {
            self.input_timer = Some(self.schedule(TimerKind::InputFlush, delay_ms, out));
        }
    }

    fn discrete_input(&mut self, now_ms: u64, input: AttachInput, out: &mut Vec<AttachOutput>) {
        let (kind, valid, message) = match input {
            AttachInput::Key(event) => (
                InputKind::Key,
                validate_key(&event),
                ClientMessage::Key(event),
            ),
            AttachInput::Ime(event) => (
                InputKind::Ime,
                validate_ime(&event),
                ClientMessage::Ime(event),
            ),
            AttachInput::Nav(command) => (
                InputKind::Nav,
                validate_nav(&command),
                ClientMessage::Nav(command),
            ),
            AttachInput::Resize(viewport) => (
                InputKind::Resize,
                validate_viewport(&viewport),
                ClientMessage::Resize(plain_resize(viewport)),
            ),
            AttachInput::Edit(command) => {
                if !self.feature_or_drop(features::EDIT, InputKind::Edit, out) {
                    return;
                }
                (
                    InputKind::Edit,
                    validate_edit(&command),
                    ClientMessage::Edit(command),
                )
            }
            AttachInput::Touch(event) => {
                if !self.feature_or_drop(features::TOUCH, InputKind::Touch, out) {
                    return;
                }
                (
                    InputKind::Touch,
                    validate_touch(&event),
                    ClientMessage::Touch(event),
                )
            }
            AttachInput::DialogReply(reply) => (
                InputKind::DialogReply,
                Ok(()),
                ClientMessage::DialogReply(reply),
            ),
            _ => return,
        };
        if let Err(error) = valid {
            out.push(AttachOutput::Notice(Notice::InvalidInput(error)));
            return;
        }
        match self.gate(true) {
            Ok(attempt) => {
                self.flush_input(now_ms, attempt, out);
                self.send_input(attempt, &message, out);
            }
            Err(reason) => out.push(dropped(kind, reason)),
        }
    }

    fn feature_or_drop(
        &self,
        feature: &str,
        input: InputKind,
        out: &mut Vec<AttachOutput>,
    ) -> bool {
        let attached = self.attempt.as_ref().is_some_and(|attempt| attempt.hello);
        if attached && !self.tab.has_feature(feature) {
            out.push(dropped(input, DropReason::Unsupported));
            return false;
        }
        true
    }

    fn sync_viewport(&mut self, now_ms: u64, out: &mut Vec<AttachOutput>) {
        if self.chrome.is_some() {
            self.sync_chrome_viewport(out);
            return;
        }
        // After a release the host restores the agent's viewport before its `control` update
        // arrives; that is not a change to undo.
        if !self.wants_control {
            return;
        }
        let Ok(attempt) = self.gate(true) else {
            return;
        };
        let scoped = self.tab.has_feature(features::VIEWPORT_SCOPE);
        let current = self.tab.viewport;
        let desired = self.desired_viewport.clone();
        let request = match (&desired, scoped) {
            (Some(wanted), true) => {
                let mobile = if self.tab.has_feature(features::MOBILE_EMULATION) {
                    wanted.mobile.clone()
                } else {
                    self.report_mobile_unsupported(&wanted.mobile, out);
                    MobileEmulation::Off
                };
                let applied = current == Some(wanted.viewport)
                    && self.tab.viewport_scope == ViewportScope::Control
                    && self.tab.mobile == mobile;
                (!applied).then(|| ResizeRequest {
                    viewport: wanted.viewport,
                    scope: Some(ViewportScope::Control),
                    mobile: (mobile != MobileEmulation::Off).then_some(mobile),
                })
            }
            (Some(wanted), false) => {
                self.report_mobile_unsupported(&wanted.mobile, out);
                if self.restore_viewport.is_none() {
                    self.restore_viewport = current;
                }
                (current != Some(wanted.viewport)).then(|| plain_resize(wanted.viewport))
            }
            (None, true) => (self.tab.viewport_scope == ViewportScope::Control)
                .then_some(self.tab.agent_viewport)
                .flatten()
                .map(|agent| ResizeRequest {
                    viewport: agent,
                    scope: Some(ViewportScope::Control),
                    mobile: Some(MobileEmulation::Off),
                }),
            (None, false) => self
                .restore_viewport
                .take()
                .filter(|agent| current != Some(*agent))
                .map(plain_resize),
        };
        let Some(request) = request else {
            return;
        };
        if self.sent_viewport.as_ref() == Some(&request) {
            return; // Already on its way.
        }
        self.flush_input(now_ms, attempt, out);
        send(attempt, &ClientMessage::Resize(request.clone()), out);
        self.sent_viewport = Some(request);
    }

    fn report_mobile_unsupported(&mut self, mobile: &MobileEmulation, out: &mut Vec<AttachOutput>) {
        if *mobile != MobileEmulation::Off && !self.mobile_unsupported_reported {
            self.mobile_unsupported_reported = true;
            out.push(dropped(InputKind::MobileEmulation, DropReason::Unsupported));
        }
    }

    fn take_control(&mut self, out: &mut Vec<AttachOutput>) {
        if self.options.mode == AttachMode::View {
            out.push(dropped(InputKind::Control, DropReason::ReadOnly));
            return;
        }
        self.wants_control = true;
        match self.gate(false) {
            Ok(attempt) => send(
                attempt,
                &ClientMessage::Control {
                    op: ControlOp::Take,
                },
                out,
            ),
            // Sent after the next host `hello`.
            Err(DropReason::NotAttached) => self.take_awaiting_hello = true,
            Err(reason) => {
                self.wants_control = false;
                out.push(dropped(InputKind::Control, reason));
            }
        }
    }

    fn release_control(&mut self, now_ms: u64, out: &mut Vec<AttachOutput>) {
        self.wants_control = false;
        self.take_awaiting_hello = false;
        if let Ok(attempt) = self.gate(true) {
            self.flush_input(now_ms, attempt, out);
            // A v1 host keeps any size; give the agent its own back before handing over.
            if let Some(agent) = self.restore_viewport.take()
                && self.tab.viewport != Some(agent)
            {
                send(attempt, &ClientMessage::Resize(plain_resize(agent)), out);
            }
            send(
                attempt,
                &ClientMessage::Control {
                    op: ControlOp::Release,
                },
                out,
            );
        }
    }

    fn update_settings(&mut self, mut update: SettingsUpdate, out: &mut Vec<AttachOutput>) {
        if let Some(stats) = update.stats {
            self.stats_wanted = stats;
            if !stats && self.tab.stats.take().is_some() {
                out.push(AttachOutput::TabChanged);
            }
        }
        let controls = update.max_fps.is_some()
            || update.quality.is_some()
            || update.scale.is_some()
            || update.codec.is_some();
        if controls && self.mode() == AttachMode::View {
            out.push(dropped(InputKind::Settings, DropReason::ReadOnly));
            update = SettingsUpdate {
                stats: update.stats,
                ..SettingsUpdate::default()
            };
        }
        if update != SettingsUpdate::default() {
            self.send_if_attached(&ClientMessage::Settings(update), out);
        }
    }

    fn contract_violation(&mut self, now_ms: u64, message: &str, out: &mut Vec<AttachOutput>) {
        let loss = Loss::Fail(AttachFailure::Unrecoverable(LinkError::HostContract {
            message: message.to_owned(),
        }));
        self.lose(now_ms, loss, true, out);
    }

    fn opened(&mut self, now_ms: u64, out: &mut Vec<AttachOutput>) {
        let Some(attempt) = self.attempt.as_mut() else {
            return;
        };
        if attempt.opened_at_ms.is_some() {
            return self.contract_violation(
                now_ms,
                "opened was reported twice for one socket",
                out,
            );
        }
        attempt.opened_at_ms = Some(now_ms);
        attempt.last_inbound_ms = now_ms;
        let id = attempt.id;
        self.video.reset();
        self.coalescer.reset();
        self.tab.reset_connection();
        self.sent_viewport = None;
        if let Some(chrome) = &mut self.chrome {
            *chrome = ChromeState::default();
            self.tab = TabState::default();
            self.watchdog_timer =
                Some(self.schedule(TimerKind::Watchdog, self.config.silence_timeout_ms, out));
            return;
        }
        let hello = ClientMessage::Hello(ClientHello {
            protocol: PROTOCOL_VERSION,
            client: self.config.client_name.clone(),
            decoders: vec!["h264".into(), "jpeg".into()],
            mode: self.options.mode.clone(),
            visible: self.visible,
            features: vec![features::SELECTION.into(), features::SCROLL_METRICS.into()],
        });
        send(id, &hello, out);
        self.watchdog_timer =
            Some(self.schedule(TimerKind::Watchdog, self.config.silence_timeout_ms, out));
        self.ping_timer = Some(self.schedule(TimerKind::Ping, self.config.ping_interval_ms, out));
    }

    fn message(&mut self, now_ms: u64, message: SocketMessage, out: &mut Vec<AttachOutput>) {
        let Some(attempt) = self.attempt.as_mut() else {
            return;
        };
        if attempt.opened_at_ms.is_none() {
            return self.contract_violation(
                now_ms,
                "a message arrived before the socket opened",
                out,
            );
        }
        let id = attempt.id;
        if self.chrome.is_some() {
            self.chrome_message(id, message, out);
            return;
        }
        attempt.last_inbound_ms = now_ms;
        match message {
            SocketMessage::Text(text) => match HostMessage::decode(&text) {
                Ok(message) => self.host_message(now_ms, id, message, out),
                Err(error) => out.push(AttachOutput::Notice(Notice::MalformedMessage(error))),
            },
            SocketMessage::Binary(bytes) => self.binary(id, &bytes, out),
        }
    }

    fn host_message(
        &mut self,
        now_ms: u64,
        attempt: AttemptId,
        message: HostMessage,
        out: &mut Vec<AttachOutput>,
    ) {
        match &message {
            HostMessage::Hello(hello) if hello.protocol != PROTOCOL_VERSION => {
                return self.reject_protocol(attempt, hello.protocol, out);
            }
            HostMessage::Error(error) => {
                out.push(AttachOutput::Notice(Notice::HostError(error.clone())));
            }
            HostMessage::Unknown { message_type, .. } => {
                out.push(AttachOutput::Notice(Notice::UnknownMessage {
                    message_type: message_type.clone(),
                }));
            }
            _ => {}
        }
        if self.tab.apply(&message) {
            out.push(AttachOutput::TabChanged);
        }
        match message {
            HostMessage::Hello(hello) => self.on_hello(attempt, hello.mode, out),
            HostMessage::Clipboard(clipboard) => out.push(AttachOutput::Clipboard {
                op: clipboard.op,
                text: clipboard.text,
            }),
            HostMessage::Viewport(_) => {
                // The host answered; re-assert the wanted viewport if something else changed it.
                self.sent_viewport = None;
                self.sync_viewport(now_ms, out);
            }
            HostMessage::Control(update) => {
                let lost = update.state.holder == Some(Holder::Other)
                    || (update.state.owner == Owner::Agent
                        && matches!(
                            update.reason,
                            Some(
                                ControlReason::Release
                                    | ControlReason::GraceExpired
                                    | ControlReason::Agent
                            )
                        ));
                if lost {
                    self.wants_control = false;
                }
                if self.tab.holds_control() {
                    self.sync_viewport(now_ms, out);
                } else {
                    self.coalescer.reset();
                    self.sent_viewport = None;
                }
            }
            _ => {}
        }
    }

    fn reject_protocol(&mut self, attempt: AttemptId, version: u32, out: &mut Vec<AttachOutput>) {
        out.push(AttachOutput::Close {
            attempt,
            code: CLOSE_PROTOCOL_UNSUPPORTED,
            reason: "protocol unsupported".to_owned(),
        });
        self.attempt = None;
        self.cancel_connection_timers(out);
        let detail =
            format!("the host offered protocol {version}, this client speaks {PROTOCOL_VERSION}");
        self.fail(AttachFailure::ProtocolUnsupported { detail }, out);
    }

    fn on_hello(&mut self, attempt: AttemptId, mode: AttachMode, out: &mut Vec<AttachOutput>) {
        if let Some(current) = self.attempt.as_mut() {
            current.hello = true;
        }
        self.retry.on_live();
        let asked = std::mem::take(&mut self.take_awaiting_hello);
        let reclaim = self.wants_control
            && mode == AttachMode::Control
            && (asked || self.tab.in_grace_period());
        self.set_state(ConnectionState::Attached { mode }, out);
        if reclaim {
            send(
                attempt,
                &ClientMessage::Control {
                    op: ControlOp::Take,
                },
                out,
            );
        } else {
            if asked {
                out.push(dropped(InputKind::Control, DropReason::ReadOnly));
            }
            self.wants_control = false;
        }
        if self.stats_wanted {
            send(
                attempt,
                &ClientMessage::Settings(SettingsUpdate {
                    stats: Some(true),
                    ..SettingsUpdate::default()
                }),
                out,
            );
        }
    }

    fn binary(&mut self, attempt: AttemptId, bytes: &[u8], out: &mut Vec<AttachOutput>) {
        let frame = match decode_frame(bytes) {
            Ok(frame) => frame,
            Err(error) => {
                if let Some(seq) = error.seq() {
                    send(attempt, &ClientMessage::Ack { seq }, out);
                }
                out.push(AttachOutput::Notice(Notice::MalformedFrame(error)));
                if let Some(reason) = self.video.gap() {
                    send(attempt, &ClientMessage::KeyframeRequest { reason }, out);
                }
                return;
            }
        };
        send(
            attempt,
            &ClientMessage::Ack {
                seq: frame.header.seq,
            },
            out,
        );
        match frame.header.kind {
            MediaKind::H264 => match self.video.accept(&frame.header, frame.payload) {
                VideoOutcome::Frame(video) => out.push(AttachOutput::Video(video)),
                VideoOutcome::Dropped { reason, request } => {
                    out.push(AttachOutput::Notice(Notice::VideoDropped(reason)));
                    if let Some(reason) = request {
                        send(attempt, &ClientMessage::KeyframeRequest { reason }, out);
                    }
                }
            },
            MediaKind::JpegStill | MediaKind::JpegThumbnail => out.push(AttachOutput::Still {
                kind: if frame.header.kind == MediaKind::JpegStill {
                    StillKind::Still
                } else {
                    StillKind::Thumbnail
                },
                pts_us: frame.header.pts_us,
                jpeg: frame.payload.to_vec(),
            }),
            MediaKind::Unknown(kind) => {
                out.push(AttachOutput::Notice(Notice::UnknownMediaKind { kind }));
            }
        }
    }

    fn timer(&mut self, now_ms: u64, token: TimerToken, out: &mut Vec<AttachOutput>) {
        match token.kind {
            TimerKind::Reconnect if self.reconnect_timer == Some(token) => {
                self.reconnect_timer = None;
                self.connect(out);
            }
            TimerKind::Ping if self.ping_timer == Some(token) => {
                self.ping_timer = None;
                if let Some(attempt) = self.open_attempt() {
                    self.next_nonce += 1;
                    let nonce = format!("p{}", self.next_nonce);
                    send(attempt, &ClientMessage::Ping { nonce }, out);
                    self.ping_timer =
                        Some(self.schedule(TimerKind::Ping, self.config.ping_interval_ms, out));
                }
            }
            TimerKind::Watchdog if self.watchdog_timer == Some(token) => {
                self.watchdog_timer = None;
                let Some(last) = self
                    .attempt
                    .as_ref()
                    .filter(|attempt| attempt.opened_at_ms.is_some())
                    .map(|attempt| attempt.last_inbound_ms)
                else {
                    return;
                };
                let silent_ms = now_ms.saturating_sub(last);
                if silent_ms >= self.config.silence_timeout_ms {
                    self.lose(
                        now_ms,
                        Loss::Retry(LinkError::Stalled { silent_ms }),
                        true,
                        out,
                    );
                } else {
                    let remaining = self.config.silence_timeout_ms - silent_ms;
                    self.watchdog_timer = Some(self.schedule(TimerKind::Watchdog, remaining, out));
                }
            }
            TimerKind::InputFlush if self.input_timer == Some(token) => {
                self.input_timer = None;
                let pending = self.coalescer.timer_fired(now_ms);
                if let (Some(event), Ok(attempt)) = (pending, self.gate(true)) {
                    self.send_input(attempt, &ClientMessage::Mouse(event), out);
                }
            }
            _ => {}
        }
    }

    fn classify_end(&self, end: SocketEnd) -> Loss {
        use AttachFailure as F;
        match end {
            SocketEnd::Closed { code, reason } => self.classify_close(code, reason),
            SocketEnd::HandshakeRejected { status: 401 } => Loss::Fail(F::AuthenticationRequired {
                detail: "the server answered the attach with HTTP 401".into(),
            }),
            SocketEnd::HandshakeRejected { status: 403 } => Loss::Fail(F::AccessDenied {
                detail: "the server answered the attach with HTTP 403".into(),
                mode: self.options.mode.clone(),
            }),
            SocketEnd::HandshakeRejected { status } => {
                Loss::Retry(LinkError::HttpStatus { status })
            }
            SocketEnd::Failed(failure) => connection_loss(failure),
        }
    }

    fn classify_close(&self, code: u16, reason: String) -> Loss {
        use AttachFailure as F;
        if self.chrome.is_some()
            && let Some(loss) = self.chrome_close(code, &reason)
        {
            return loss;
        }
        match code {
            CLOSE_TAB_GONE => Loss::Close(ClosedReason::TabEnded {
                reason: self.tab.closed.clone(),
                detail: reason,
            }),
            CLOSE_SERVER_ERROR => Loss::Fail(F::ServerError { reason }),
            CLOSE_WRONG_REPLICA if self.options.slice_key.is_some() && !self.keyless => {
                Loss::Keyless(LinkError::SocketClosed { code, reason })
            }
            CLOSE_WRONG_REPLICA => Loss::Fail(F::WrongReplica),
            CLOSE_POLICY_VIOLATION if reason == "authentication required" => {
                Loss::Fail(F::AuthenticationRequired { detail: reason })
            }
            CLOSE_POLICY_VIOLATION => Loss::Fail(F::AccessDenied {
                detail: reason,
                mode: self.options.mode.clone(),
            }),
            CLOSE_CONTROL_NOT_PERMITTED => Loss::Fail(F::AccessDenied {
                detail: reason,
                mode: AttachMode::Control,
            }),
            CLOSE_PROTOCOL_UNSUPPORTED => Loss::Fail(F::ProtocolUnsupported { detail: reason }),
            CLOSE_PROTOCOL_ERROR | CLOSE_TOO_BIG => {
                Loss::Fail(F::ProtocolViolation { code, reason })
            }
            code if is_transport_close(code) || code == CLOSE_TRY_AGAIN_LATER => {
                Loss::Retry(LinkError::SocketClosed { code, reason })
            }
            code => Loss::Close(ClosedReason::ServerClosed { code, reason }),
        }
    }

    fn cancel_connection_timers(&mut self, out: &mut Vec<AttachOutput>) {
        for token in [
            self.ping_timer.take(),
            self.watchdog_timer.take(),
            self.input_timer.take(),
        ]
        .into_iter()
        .flatten()
        {
            out.push(AttachOutput::CancelTimer { token });
        }
        self.coalescer.reset();
    }

    fn end_attempt(
        &mut self,
        close_reason: Option<&str>,
        out: &mut Vec<AttachOutput>,
    ) -> Option<u64> {
        let attempt = self.attempt.take()?;
        if let Some(reason) = close_reason {
            out.push(AttachOutput::Close {
                attempt: attempt.id,
                code: CLOSE_NORMAL,
                reason: reason.to_owned(),
            });
        }
        self.cancel_connection_timers(out);
        attempt.opened_at_ms
    }

    fn lose(&mut self, now_ms: u64, loss: Loss, close: bool, out: &mut Vec<AttachOutput>) {
        if self.attempt.is_none() {
            return;
        }
        let live_for_ms = self
            .end_attempt(close.then_some("client reconnecting"), out)
            .map(|opened_at| now_ms.saturating_sub(opened_at));
        let error = match loss {
            Loss::Fail(error) => return self.fail(error, out),
            Loss::Close(reason) => {
                let ended = match &reason {
                    ClosedReason::TabEnded { reason, .. } => Some(reason.clone()),
                    ClosedReason::ServerClosed { .. } => None,
                };
                self.set_state(ConnectionState::Closed { reason }, out);
                if let Some(reason) = ended {
                    out.push(AttachOutput::TabEnded { reason });
                }
                return;
            }
            Loss::Keyless(reason) => {
                self.keyless = true;
                self.set_state(
                    ConnectionState::Reconnecting {
                        reason,
                        failures: 0,
                        delay_ms: 0,
                    },
                    out,
                );
                return self.connect(out);
            }
            Loss::Retry(error) => error,
        };
        match self.retry.after_loss(&error, live_for_ms, &mut self.jitter) {
            RetryDecision::GiveUp => self.fail(AttachFailure::Unrecoverable(error), out),
            RetryDecision::Reconnect { failures, .. } if failures > self.config.max_reconnects => {
                self.fail(
                    AttachFailure::ReconnectBudgetExhausted {
                        last: error,
                        attempts: failures - 1,
                    },
                    out,
                );
            }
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
                    self.connect(out);
                } else {
                    self.reconnect_timer = Some(self.schedule(TimerKind::Reconnect, delay_ms, out));
                }
            }
        }
    }

    fn fail(&mut self, error: AttachFailure, out: &mut Vec<AttachOutput>) {
        self.set_state(ConnectionState::Failed { error }, out);
    }

    fn set_state(&mut self, state: ConnectionState, out: &mut Vec<AttachOutput>) {
        if self.state != state {
            self.state = state.clone();
            out.push(AttachOutput::ConnectionChanged { state });
        }
    }
}

const fn plain_resize(viewport: Viewport) -> ResizeRequest {
    ResizeRequest {
        viewport,
        scope: None,
        mobile: None,
    }
}

fn send(attempt: AttemptId, message: &ClientMessage, out: &mut Vec<AttachOutput>) {
    queue_encoded(attempt, message.encode(), out);
}

fn queue_encoded(
    attempt: AttemptId,
    encoded: Result<String, MessageError>,
    out: &mut Vec<AttachOutput>,
) {
    match encoded {
        Ok(text) => out.push(AttachOutput::Send {
            attempt,
            message: SocketMessage::Text(text),
        }),
        Err(error) => out.push(AttachOutput::Notice(Notice::MalformedMessage(error))),
    }
}

const fn dropped(input: InputKind, reason: DropReason) -> AttachOutput {
    AttachOutput::Notice(Notice::InputDropped { input, reason })
}

fn connection_loss(failure: ConnectionFailure) -> Loss {
    match failure {
        ConnectionFailure::AuthenticationRequired { message } => {
            Loss::Fail(AttachFailure::AuthenticationRequired { detail: message })
        }
        failure @ ConnectionFailure::Transport(_) => Loss::Retry(LinkError::Connection(failure)),
    }
}

#[cfg(test)]
#[path = "attach_tests.rs"]
mod tests;
