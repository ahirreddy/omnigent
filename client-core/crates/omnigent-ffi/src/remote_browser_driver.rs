use std::collections::HashMap;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};

use futures::StreamExt;
use futures::channel::mpsc::{self, UnboundedReceiver, UnboundedSender};
use futures::future::AbortHandle;
use omnigent_core::realtime::{AttemptId, SocketMessage, SplitMix64};
use omnigent_core::remote_browser as core;
use omnigent_protocol::remote_browser as wire;

use super::{
    ChromeBrowserAction, ChromeBrowserFrame, ImeInput, KeyInput, KeyframeReason, MouseInput,
    MouseKind, NavOp, RemoteBrowserCapabilities, RemoteBrowserCursor, RemoteBrowserListener,
    RemoteBrowserNotice, RemoteBrowserSettingsUpdate, RemoteBrowserSnapshot, RemoteEditOp,
    RemoteViewport, RemoteViewportRequest, RemoteViewportScope, SandboxChromeTransport, StillImage,
    StillKind, TouchInput, invalid_input, mode_of,
};
use crate::engine::lock;
use crate::errors::CoreError;
use crate::host::{MessageSink, SocketEvent, WebSocketHandle, WebSocketTransport};
use crate::macros::debug_name;
use crate::runtime::{Host, Sessions, post};

const VIDEO_QUEUE_FRAMES: usize = 4;

pub(crate) struct Target {
    pub(super) session_id: String,
    pub(super) tab_id: Option<String>,
    pub(super) sandbox: Option<Arc<dyn SandboxChromeTransport>>,
    pub(crate) options: core::AttachOptions,
}

pub(crate) enum Msg {
    Input(core::AttachInput),
    Shutdown,
}

struct Socket {
    handle: Arc<dyn WebSocketHandle>,
    outbox: UnboundedSender<SocketMessage>,
}

struct VideoPipe {
    queue: Mutex<core::VideoQueue>,
    armed: AtomicBool,
    wake: UnboundedSender<()>,
}

impl VideoPipe {
    fn push(&self, frame: core::VideoFrame) -> bool {
        let outcome = lock(&self.queue).push(frame);
        if !self.armed.swap(true, Ordering::AcqRel) {
            post(&self.wake, ());
        }
        matches!(outcome, core::QueuePush::Overflowed { .. })
    }

    fn pop(&self) -> Option<core::VideoFrame> {
        lock(&self.queue).pop()
    }

    fn clear(&self) {
        lock(&self.queue).clear();
    }
}

pub(crate) struct Loop {
    machine: core::RemoteBrowserAttach<SplitMix64>,
    sessions: Arc<Sessions>,
    host: Host,
    transport: Option<Arc<dyn WebSocketTransport>>,
    listener: Arc<dyn RemoteBrowserListener>,
    pub(crate) target: Target,
    pub(crate) tx: UnboundedSender<Msg>,
    sockets: HashMap<AttemptId, Socket>,
    pub(crate) timers: HashMap<u64, AbortHandle>,
    video: Arc<VideoPipe>,
    state_dirty: bool,
}

impl Loop {
    pub(crate) async fn run(mut self, mut rx: UnboundedReceiver<Msg>) {
        while let Some(message) = rx.next().await {
            match message {
                Msg::Input(input) => self.handle(input),
                Msg::Shutdown => {
                    self.handle(core::AttachInput::Stop);
                    for timer in self.timers.values() {
                        timer.abort();
                    }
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
        self.flush_state();
    }

    fn flush_state(&mut self) {
        if !std::mem::take(&mut self.state_dirty) {
            return;
        }
        let (snapshot, cursor_error) = snapshot(&self.machine);
        self.listener.on_state(snapshot);
        if let Some(error) = cursor_error {
            self.listener.on_notice(RemoteBrowserNotice {
                message: error,
                user_facing: false,
            });
        }
    }

    #[allow(
        clippy::too_many_lines,
        reason = "flat dispatch table for remote browser attach outputs"
    )]
    pub(crate) fn output(&mut self, output: core::AttachOutput) {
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
                self.video.clear();
            }
            O::ScheduleTimer { token, delay_ms } => {
                let tx = self.tx.clone();
                let timer = self.host.after(delay_ms, move || {
                    post(&tx, Msg::Input(core::AttachInput::TimerFired { token }));
                });
                self.timers.insert(token.id, timer);
            }
            O::CancelTimer { token } => {
                if let Some(timer) = self.timers.remove(&token.id) {
                    timer.abort();
                }
            }
            O::ConnectionChanged { .. } | O::TabChanged => self.state_dirty = true,
            O::Video(frame) => {
                if self.video.push(frame) {
                    self.handle(core::AttachInput::RequestKeyframe {
                        reason: wire::KeyframeReason::Flush,
                    });
                }
            }
            O::ChromeFrame {
                width,
                height,
                jpeg,
            } => {
                self.flush_state();
                self.listener.on_chrome_frame(ChromeBrowserFrame {
                    width,
                    height,
                    jpeg,
                });
            }
            O::Still { kind, pts_us, jpeg } => {
                self.flush_state();
                self.listener.on_still(StillImage {
                    kind: if kind == wire::StillKind::Thumbnail {
                        StillKind::Thumbnail
                    } else {
                        StillKind::Still
                    },
                    pts_us,
                    jpeg,
                });
            }
            O::Clipboard { op, text } => {
                self.flush_state();
                let op = if op == wire::EditOp::Cut {
                    RemoteEditOp::Cut
                } else {
                    RemoteEditOp::Copy
                };
                self.listener.on_clipboard(op, text);
            }
            O::TabEnded { reason } => {
                self.flush_state();
                self.listener.on_closed(reason);
            }
            O::Notice(notice) => {
                self.flush_state();
                self.listener.on_notice(describe(&notice));
            }
        }
    }

    fn sink_for(&self, attempt: AttemptId) -> Arc<MessageSink> {
        let tx = self.tx.clone();
        MessageSink::new(move |event| {
            let input = match event {
                SocketEvent::Opened => core::AttachInput::Opened { attempt },
                SocketEvent::Message(message) => core::AttachInput::Message { attempt, message },
                SocketEvent::Ended(end) => core::AttachInput::Ended { attempt, end },
            };
            post(&tx, Msg::Input(input));
        })
    }

    fn connect(&mut self, attempt: AttemptId, options: &core::AttachOptions) {
        let failed = |message: String| core::AttachInput::ConnectFailed {
            attempt,
            error: omnigent_core::http::TransportError::Other { message },
        };
        let session = &self.target.session_id;
        let sink = self.sink_for(attempt);
        let opened = if let Some(sandbox) = &self.target.sandbox {
            let Some(server) = self.sessions.connected_server() else {
                self.handle(failed(
                    "Connect to the workspace to use Remote Chrome.".into(),
                ));
                return;
            };
            sandbox.open_sandbox_chrome(session.clone(), server.scope.account_id(), sink)
        } else {
            let Some(transport) = &self.transport else {
                self.handle(failed(
                    "remote browsers are not available in the offline demo".into(),
                ));
                return;
            };
            let request = match &self.target.tab_id {
                Some(tab) => self
                    .sessions
                    .remote_browser_attach_request(session, tab, options),
                None => self
                    .sessions
                    .chrome_browser_attach_request(session, options),
            };
            let request = match request {
                Ok(request) => request,
                Err(error) => {
                    self.handle(failed(error.to_string()));
                    return;
                }
            };
            transport.open_socket(request, sink)
        };
        let handle = match opened {
            Ok(handle) => handle,
            Err(error) => {
                self.handle(core::AttachInput::ConnectFailed { attempt, error });
                return;
            }
        };
        let tx = self.tx.clone();
        let outbox = self
            .host
            .spawn_socket_writer(Arc::clone(&handle), move |error| {
                post(
                    &tx,
                    Msg::Input(core::AttachInput::SendFailed { attempt, error }),
                );
            });
        self.sockets.insert(attempt, Socket { handle, outbox });
    }
}

fn snapshot(
    machine: &core::RemoteBrowserAttach<SplitMix64>,
) -> (RemoteBrowserSnapshot, Option<String>) {
    let tab = machine.tab();
    let (custom, cursor_error) = match tab.custom_cursor() {
        None => (None, None),
        Some(Ok(image)) => (Some(image), None),
        Some(Err(error)) => (None, Some(error)),
    };
    let keyword = if custom.is_none() && tab.cursor_keyword() == "custom" {
        "default".to_owned()
    } else {
        tab.cursor_keyword().to_owned()
    };
    let snapshot = RemoteBrowserSnapshot {
        chrome: machine.chrome().cloned(),
        connection: machine.connection().clone().into(),
        mode: tab.mode.as_ref().map(mode_of),
        profile: tab.profile.clone(),
        host_version: tab.host_version.clone(),
        nav: tab.nav.clone(),
        control: tab.control.clone().map(Into::into),
        wants_control: machine.wants_control(),
        cursor: RemoteBrowserCursor { keyword, custom },
        text_input: tab.text_input.clone().into(),
        viewport: tab.viewport,
        viewport_scope: if tab.viewport_scope == wire::ViewportScope::Control {
            RemoteViewportScope::Control
        } else {
            RemoteViewportScope::Tab
        },
        mobile: tab.mobile.clone().into(),
        agent_viewport: tab.agent_viewport,
        selection: tab.selection,
        scroll: tab.scroll,
        capabilities: RemoteBrowserCapabilities {
            viewport_scope: tab.has_feature(wire::features::VIEWPORT_SCOPE),
            mobile_emulation: tab.has_feature(wire::features::MOBILE_EMULATION),
            edit: tab.has_feature(wire::features::EDIT),
            selection: tab.has_feature(wire::features::SELECTION),
            scroll_metrics: tab.has_feature(wire::features::SCROLL_METRICS),
            touch: tab.has_feature(wire::features::TOUCH),
        },
        codecs: tab.codecs.clone(),
        settings: tab.settings.clone().map(Into::into),
        stats: tab.stats.clone(),
        dialogs: tab.dialogs.clone(),
    };
    (snapshot, cursor_error)
}

const fn input_name(input: core::InputKind) -> &'static str {
    match input {
        core::InputKind::Mouse => "mouse input",
        core::InputKind::Key => "key input",
        core::InputKind::Ime => "text input",
        core::InputKind::Nav => "navigation",
        core::InputKind::Resize => "resize",
        core::InputKind::DialogReply => "dialog reply",
        core::InputKind::Control => "control request",
        core::InputKind::Settings => "settings change",
        core::InputKind::Still => "still request",
        core::InputKind::Edit => "edit command",
        core::InputKind::Touch => "touch input",
        core::InputKind::MobileEmulation => "mobile emulation",
    }
}

fn user_message(notice: &core::Notice) -> Option<String> {
    use core::Notice as N;
    match notice {
        N::HostError(error) => match error.code.as_str() {
            "navigation_failed" => Some(format!("The page could not be loaded: {}", error.message)),
            "unsupported" => Some(sentence(&error.message)),
            "control_not_permitted" => Some("This browser tab is view-only.".to_owned()),
            "not_in_control" => Some("Take over to control the page.".to_owned()),
            _ => None,
        },
        N::InputDropped { reason, input } => match reason {
            core::DropReason::ReadOnly => Some("This browser tab is view-only.".to_owned()),
            core::DropReason::NotInControl => Some(format!(
                "{} not sent: take control first",
                input_name(*input)
            )),
            core::DropReason::Unsupported => Some(format!(
                "The agent's browser is too old for {}; update it on the agent's machine.",
                input_name(*input)
            )),
            core::DropReason::NotAttached => None,
        },
        _ => None,
    }
}

fn sentence(text: &str) -> String {
    let mut chars = text.chars();
    let mut out: String = chars
        .next()
        .map(|first| first.to_uppercase().chain(chars).collect())
        .unwrap_or_default();
    if !out.ends_with('.') {
        out.push('.');
    }
    out
}

pub(crate) fn describe(notice: &core::Notice) -> RemoteBrowserNotice {
    use core::Notice as N;
    if let Some(message) = user_message(notice) {
        return RemoteBrowserNotice {
            message,
            user_facing: true,
        };
    }
    let message = match notice {
        N::ChromeNotice(message) => {
            return RemoteBrowserNotice {
                message: message.clone(),
                user_facing: true,
            };
        }
        N::UnknownMessage { message_type } => {
            format!("ignored an unknown browser message {message_type:?}")
        }
        N::MalformedMessage(error) => format!("unreadable browser message: {error}"),
        N::MalformedFrame(error) => format!("unreadable browser frame: {error}"),
        N::UnknownMediaKind { kind } => format!("ignored an unknown browser frame kind {kind}"),
        N::VideoDropped(core::VideoDrop::AwaitingKeyframe { stream_id }) => {
            format!("dropped a video frame of stream {stream_id} while waiting for a keyframe")
        }
        N::VideoDropped(core::VideoDrop::Malformed(error)) => {
            format!("dropped an unreadable video frame: {error}")
        }
        N::HostError(error) => format!("browser host error {}: {}", error.code, error.message),
        N::InputDropped { input, .. } => {
            format!(
                "{} not sent: the browser is not connected",
                input_name(*input)
            )
        }
        N::InvalidInput(error) => format!("invalid browser input: {error}"),
    };
    RemoteBrowserNotice {
        message,
        user_facing: false,
    }
}

/// Active remote browser attach driver.
#[derive(uniffi::Object)]
pub struct RemoteBrowserDriver {
    tx: UnboundedSender<Msg>,
}

debug_name!(RemoteBrowserDriver);

impl Drop for RemoteBrowserDriver {
    fn drop(&mut self) {
        post(&self.tx, Msg::Shutdown);
    }
}

impl RemoteBrowserDriver {
    fn send(&self, input: core::AttachInput) {
        post(&self.tx, Msg::Input(input));
    }

    fn send_validated<T>(
        &self,
        value: T,
        validate: impl FnOnce(&T) -> Result<(), core::input::InputError>,
        wrap: impl FnOnce(T) -> core::AttachInput,
    ) -> Result<(), CoreError> {
        validate(&value).map_err(|error| invalid_input(&error))?;
        self.send(wrap(value));
        Ok(())
    }
}

#[uniffi::export]
impl RemoteBrowserDriver {
    /// Starts or restarts attaching with a fresh reconnect budget.
    pub fn start(&self) {
        self.send(core::AttachInput::Start);
    }

    /// Sends a Chrome page action while attached for control.
    pub fn chrome_tab(&self, action: ChromeBrowserAction) {
        self.send(core::AttachInput::ChromeTab(action));
    }

    /// Detaches and closes the socket.
    pub fn stop(&self) {
        self.send(core::AttachInput::Stop);
    }

    /// Signals foreground visibility to redial immediately or reset reconnect budget.
    pub fn foreground(&self) {
        self.send(core::AttachInput::Foreground);
    }

    /// Sets local tab visibility so hidden tabs pause video.
    pub fn set_visible(&self, visible: bool) {
        self.send(core::AttachInput::SetVisible { visible });
    }

    /// Requests an IDR keyframe for `reason`.
    pub fn request_keyframe(&self, reason: KeyframeReason) {
        self.send(core::AttachInput::RequestKeyframe {
            reason: reason.into(),
        });
    }

    /// Requests a JPEG still or thumbnail delivered via `on_still`.
    pub fn request_still(&self, kind: StillKind) {
        self.send(core::AttachInput::RequestStill { kind: kind.into() });
    }

    /// Sends mouse input while holding control.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError::RemoteBrowser`] for invalid input.
    pub fn mouse(&self, input: MouseInput) -> Result<(), CoreError> {
        let discrete = matches!(input.kind, MouseKind::Down | MouseKind::Up);
        let wheel = input.kind == MouseKind::Wheel;
        let event = wire::MouseEvent {
            kind: input.kind.into(),
            x: input.x,
            y: input.y,
            button: input.button.map(Into::into),
            clicks: discrete.then_some(input.clicks),
            modifiers: input.modifiers,
            dx: wheel.then_some(input.dx),
            dy: wheel.then_some(input.dy),
        };
        self.send_validated(event, core::input::validate_mouse, core::AttachInput::Mouse)
    }

    /// Resolves and sends keyboard input.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError::RemoteBrowser`] for invalid input.
    pub fn key(&self, input: KeyInput) -> Result<(), CoreError> {
        let (code, key) = core::keymap::resolve(
            input.code.as_deref(),
            input.mac_key_code,
            input.hid_usage,
            &input.key,
        );
        let event = wire::KeyEvent {
            kind: input.kind.into(),
            code,
            key,
            text: input.text,
            modifiers: input.modifiers,
            repeat: input.repeat,
        };
        self.send_validated(event, core::input::validate_key, core::AttachInput::Key)
    }

    /// Sends IME composition or commit input.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError::RemoteBrowser`] for invalid input.
    pub fn ime(&self, input: ImeInput) -> Result<(), CoreError> {
        let event = wire::ImeEvent {
            op: input.op.into(),
            text: input.text,
            selection: input.selection,
            replacement: input.replacement,
        };
        self.send_validated(event, core::input::validate_ime, core::AttachInput::Ime)
    }

    /// Sends a navigation command while holding control.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError::RemoteBrowser`] for invalid input.
    pub fn nav(&self, op: NavOp, url: Option<String>) -> Result<(), CoreError> {
        self.send_validated(
            wire::NavCommand { op: op.into(), url },
            core::input::validate_nav,
            core::AttachInput::Nav,
        )
    }

    /// Resizes the remote tab viewport while holding control.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError::RemoteBrowser`] for out-of-range dimensions.
    pub fn resize(&self, viewport: RemoteViewport) -> Result<(), CoreError> {
        self.send_validated(
            viewport,
            core::input::validate_viewport,
            core::AttachInput::Resize,
        )
    }

    /// Sets or clears the desired control-scoped viewport.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError::RemoteBrowser`] for out-of-range dimensions.
    pub fn set_viewport(&self, request: Option<RemoteViewportRequest>) -> Result<(), CoreError> {
        let request = request.map(|request| core::ViewportRequest {
            viewport: request.viewport,
            mobile: request.mobile.into(),
        });
        if let Some(request) = &request {
            core::input::validate_viewport(&request.viewport)
                .map_err(|error| invalid_input(&error))?;
        }
        self.send(core::AttachInput::SetViewport(request));
        Ok(())
    }

    /// Sends a clipboard or editing command on protocol v1.1 hosts.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError::RemoteBrowser`] for invalid paste payload.
    pub fn edit(&self, op: RemoteEditOp, text: Option<String>) -> Result<(), CoreError> {
        self.send_validated(
            wire::EditCommand {
                op: op.into(),
                text,
            },
            core::input::validate_edit,
            core::AttachInput::Edit,
        )
    }

    /// Sends one touch point on protocol v1.1 hosts.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError::RemoteBrowser`] for invalid touch parameters.
    pub fn touch(&self, input: TouchInput) -> Result<(), CoreError> {
        let event = wire::TouchEvent {
            kind: input.kind.into(),
            id: input.id,
            x: input.x,
            y: input.y,
            radius: input.radius,
            pressure: input.pressure,
            modifiers: input.modifiers,
        };
        self.send_validated(event, core::input::validate_touch, core::AttachInput::Touch)
    }

    /// Requests user control over the remote tab.
    pub fn take_control(&self) {
        self.send(core::AttachInput::TakeControl);
    }

    /// Releases user control back to the agent.
    pub fn release_control(&self) {
        self.send(core::AttachInput::ReleaseControl);
    }

    /// Replies to an open JavaScript dialog.
    pub fn reply_dialog(&self, id: String, accept: bool, text: Option<String>) {
        self.send(core::AttachInput::DialogReply(wire::DialogReply {
            id,
            accept,
            text,
        }));
    }

    /// Updates remote stream encoding settings.
    pub fn update_settings(&self, update: RemoteBrowserSettingsUpdate) {
        self.send(core::AttachInput::UpdateSettings(update.into()));
    }
}

pub(super) fn spawn(
    host: Host,
    sessions: Arc<Sessions>,
    transport: Option<Arc<dyn WebSocketTransport>>,
    target: Target,
    listener: Arc<dyn RemoteBrowserListener>,
    seed: u64,
) -> Arc<RemoteBrowserDriver> {
    let (tx, rx) = mpsc::unbounded();
    let (wake, mut woken) = mpsc::unbounded::<()>();
    let video = Arc::new(VideoPipe {
        queue: Mutex::new(core::VideoQueue::new(VIDEO_QUEUE_FRAMES)),
        armed: AtomicBool::new(false),
        wake,
    });
    let config = core::AttachConfig {
        client_name: format!("omnigent-native/{}", env!("CARGO_PKG_VERSION")),
        ..core::AttachConfig::default()
    };
    let jitter = SplitMix64::new(seed);
    let machine = if target.tab_id.is_some() {
        core::RemoteBrowserAttach::new(config, target.options.clone(), jitter)
    } else {
        core::RemoteBrowserAttach::new_chrome(config, target.options.clone(), jitter)
    };
    let pipe = Arc::downgrade(&video);
    let video_listener = Arc::clone(&listener);
    host.spawn(async move {
        while woken.next().await.is_some() {
            let Some(pipe) = pipe.upgrade() else { return };
            pipe.armed.store(false, Ordering::Release);
            while let Some(frame) = pipe.pop() {
                video_listener.on_video(frame);
            }
        }
    });
    let attach = Loop {
        machine,
        sessions,
        host: host.clone(),
        transport,
        listener,
        target,
        tx: tx.clone(),
        sockets: HashMap::new(),
        timers: HashMap::new(),
        video,
        state_dirty: false,
    };
    host.spawn(attach.run(rx));
    Arc::new(RemoteBrowserDriver { tx })
}

#[cfg(test)]
pub(crate) fn idle_loop(
    host: Host,
    sessions: Arc<Sessions>,
    transport: Option<Arc<dyn WebSocketTransport>>,
    listener: Arc<dyn RemoteBrowserListener>,
) -> (Loop, UnboundedReceiver<Msg>) {
    let (tx, rx) = mpsc::unbounded();
    let (wake, _woken) = mpsc::unbounded::<()>();
    let target = Target {
        sandbox: None,
        session_id: "conv_a".into(),
        tab_id: Some("btab_7f3a9c2e".into()),
        options: core::AttachOptions {
            mode: wire::AttachMode::Control,
            slice_key: None,
        },
    };
    let attach = Loop {
        machine: core::RemoteBrowserAttach::new(
            core::AttachConfig::default(),
            target.options.clone(),
            SplitMix64::new(1),
        ),
        sessions,
        host,
        transport,
        listener,
        target,
        tx,
        sockets: HashMap::new(),
        timers: HashMap::new(),
        video: Arc::new(VideoPipe {
            queue: Mutex::new(core::VideoQueue::new(VIDEO_QUEUE_FRAMES)),
            armed: AtomicBool::new(false),
            wake,
        }),
        state_dirty: false,
    };
    (attach, rx)
}
