use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};

use futures::StreamExt;
use futures::channel::mpsc::{self, UnboundedReceiver, UnboundedSender};
use omnigent_core::realtime::{AttemptId, SplitMix64};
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
use crate::host::WebSocketTransport;
use crate::macros::{debug_name, export_impl};
use crate::runtime::{AttachMsg, Host, Sessions, SocketIo, post, socket_callbacks};

const VIDEO_QUEUE_FRAMES: usize = 4;
type BrowserMsg = AttachMsg<core::AttachInput>;

pub(crate) struct Target {
    pub(super) session_id: String,
    pub(super) tab_id: Option<String>,
    pub(super) sandbox: Option<Arc<dyn SandboxChromeTransport>>,
    pub(crate) options: core::AttachOptions,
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
}

pub(crate) struct Loop {
    machine: core::RemoteBrowserAttach<SplitMix64>,
    sessions: Arc<Sessions>,
    io: SocketIo,
    transport: Option<Arc<dyn WebSocketTransport>>,
    listener: Arc<dyn RemoteBrowserListener>,
    pub(crate) target: Target,
    pub(crate) tx: UnboundedSender<BrowserMsg>,
    video: Arc<VideoPipe>,
    state_dirty: bool,
}

impl Loop {
    pub(crate) async fn run(mut self, mut rx: UnboundedReceiver<BrowserMsg>) {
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
        self.flush_state();
    }

    fn flush_state(&mut self) {
        if !std::mem::take(&mut self.state_dirty) {
            return;
        }
        let (snap, cursor_error) = snapshot(&self.machine);
        self.listener.on_state(snap);
        if let Some(message) = cursor_error {
            self.listener.on_notice(RemoteBrowserNotice {
                message,
                user_facing: false,
            });
        }
    }

    pub(crate) fn output(&mut self, output: core::AttachOutput) {
        use core::AttachOutput as O;
        match output {
            O::Connect { attempt, options } => self.connect(attempt, &options),
            O::Send { attempt, message } => self.io.send(attempt, message),
            O::Close {
                attempt,
                code,
                reason,
            } => {
                self.io.close(attempt, code, reason);
                lock(&self.video.queue).clear();
            }
            O::ScheduleTimer { token, delay_ms } => self.io.schedule(
                token.id,
                delay_ms,
                &self.tx,
                AttachMsg::Input(core::AttachInput::TimerFired { token }),
            ),
            O::CancelTimer { token } => self.io.cancel_timer(token.id),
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
                let kind = if kind == wire::StillKind::Thumbnail {
                    StillKind::Thumbnail
                } else {
                    StillKind::Still
                };
                self.listener.on_still(StillImage { kind, pts_us, jpeg });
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

    fn connect(&mut self, attempt: AttemptId, options: &core::AttachOptions) {
        let failed = |message: String| core::AttachInput::ConnectFailed {
            attempt,
            error: omnigent_core::http::TransportError::Other { message },
        };
        let session = &self.target.session_id;
        let (on_ev, on_err) = socket_callbacks!(AttachMsg::Input, core::AttachInput, attempt);
        let opened = if let Some(sandbox) = &self.target.sandbox {
            let Some(server) = self.sessions.connected_server() else {
                self.handle(failed(
                    "Connect to the workspace to use Remote Chrome.".into(),
                ));
                return;
            };
            self.io.open(
                attempt,
                &self.tx,
                on_ev,
                |s| sandbox.open_sandbox_chrome(session.clone(), server.scope.account_id(), s),
                on_err,
            )
        } else {
            let Some(transport) = &self.transport else {
                self.handle(failed(
                    "remote browsers are not available in the offline demo".into(),
                ));
                return;
            };
            let req = match &self.target.tab_id {
                Some(tab) => self
                    .sessions
                    .remote_browser_attach_request(session, tab, options),
                None => self
                    .sessions
                    .chrome_browser_attach_request(session, options),
            };
            let req = match req {
                Ok(r) => r,
                Err(e) => {
                    self.handle(failed(e.to_string()));
                    return;
                }
            };
            self.io.open(
                attempt,
                &self.tx,
                on_ev,
                |s| transport.open_socket(req, s),
                on_err,
            )
        };
        if let Err(error) = opened {
            self.handle(core::AttachInput::ConnectFailed { attempt, error });
        }
    }
}

fn snapshot(
    machine: &core::RemoteBrowserAttach<SplitMix64>,
) -> (RemoteBrowserSnapshot, Option<String>) {
    let tab = machine.tab();
    let (custom, cursor_error) = match tab.custom_cursor() {
        None => (None, None),
        Some(Ok(img)) => (Some(img), None),
        Some(Err(e)) => (None, Some(e)),
    };
    let keyword = if custom.is_none() && tab.cursor_keyword() == "custom" {
        "default"
    } else {
        tab.cursor_keyword()
    }
    .to_owned();
    let snap = RemoteBrowserSnapshot {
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
    (snap, cursor_error)
}

const fn input_name(input: core::InputKind) -> &'static str {
    use core::InputKind as K;
    match input {
        K::Mouse => "mouse input",
        K::Key => "key input",
        K::Ime => "text input",
        K::Nav => "navigation",
        K::Resize => "resize",
        K::DialogReply => "dialog reply",
        K::Control => "control request",
        K::Settings => "settings change",
        K::Still => "still request",
        K::Edit => "edit command",
        K::Touch => "touch input",
        K::MobileEmulation => "mobile emulation",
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
    use core::{DropReason as D, Notice as N, VideoDrop as V};
    let (user_facing, message) = match notice {
        N::ChromeNotice(m) => (true, m.clone()),
        N::HostError(e) => match e.code.as_str() {
            "navigation_failed" => (true, format!("The page could not be loaded: {}", e.message)),
            "unsupported" => (true, sentence(&e.message)),
            "control_not_permitted" => (true, "This browser tab is view-only.".to_owned()),
            "not_in_control" => (true, "Take over to control the page.".to_owned()),
            _ => (
                false,
                format!("browser host error {}: {}", e.code, e.message),
            ),
        },
        N::InputDropped { reason, input } => match reason {
            D::ReadOnly => (true, "This browser tab is view-only.".to_owned()),
            D::NotInControl => (
                true,
                format!("{} not sent: take control first", input_name(*input)),
            ),
            D::Unsupported => (
                true,
                format!(
                    "The agent's browser is too old for {}; update it on the agent's machine.",
                    input_name(*input)
                ),
            ),
            D::NotAttached => (
                false,
                format!(
                    "{} not sent: the browser is not connected",
                    input_name(*input)
                ),
            ),
        },
        N::UnknownMessage { message_type } => (
            false,
            format!("ignored an unknown browser message {message_type:?}"),
        ),
        N::MalformedMessage(e) => (false, format!("unreadable browser message: {e}")),
        N::MalformedFrame(e) => (false, format!("unreadable browser frame: {e}")),
        N::UnknownMediaKind { kind } => (
            false,
            format!("ignored an unknown browser frame kind {kind}"),
        ),
        N::VideoDropped(V::AwaitingKeyframe { stream_id }) => (
            false,
            format!("dropped a video frame of stream {stream_id} while waiting for a keyframe"),
        ),
        N::VideoDropped(V::Malformed(e)) => {
            (false, format!("dropped an unreadable video frame: {e}"))
        }
        N::InvalidInput(e) => (false, format!("invalid browser input: {e}")),
    };
    RemoteBrowserNotice {
        message,
        user_facing,
    }
}

#[derive(uniffi::Object)]
pub struct RemoteBrowserDriver {
    tx: UnboundedSender<BrowserMsg>,
}

debug_name!(RemoteBrowserDriver);

impl Drop for RemoteBrowserDriver {
    fn drop(&mut self) {
        post(&self.tx, AttachMsg::Shutdown);
    }
}

impl RemoteBrowserDriver {
    fn send(&self, input: core::AttachInput) {
        post(&self.tx, AttachMsg::Input(input));
    }

    fn send_validated<T>(
        &self,
        value: T,
        validate: impl FnOnce(&T) -> Result<(), core::input::InputError>,
        wrap: impl FnOnce(T) -> core::AttachInput,
    ) -> Result<(), CoreError> {
        validate(&value).map_err(|e| invalid_input(&e))?;
        self.send(wrap(value));
        Ok(())
    }
}

export_impl!(RemoteBrowserDriver {
    fn start() -> () => |this| this.send(core::AttachInput::Start);
    fn chrome_tab(action: ChromeBrowserAction) -> () => |this| this.send(core::AttachInput::ChromeTab(action));
    fn stop() -> () => |this| this.send(core::AttachInput::Stop);
    fn foreground() -> () => |this| this.send(core::AttachInput::Foreground);
    fn set_visible(visible: bool) -> () => |this| this.send(core::AttachInput::SetVisible { visible });
    fn request_keyframe(reason: KeyframeReason) -> () => |this|
        this.send(core::AttachInput::RequestKeyframe { reason: reason.into() });
    fn request_still(kind: StillKind) -> () => |this|
        this.send(core::AttachInput::RequestStill { kind: kind.into() });
    fn mouse(input: MouseInput) -> Result<(), CoreError> => |this| {
        let discrete = matches!(input.kind, MouseKind::Down | MouseKind::Up);
        let wheel = input.kind == MouseKind::Wheel;
        this.send_validated(
            wire::MouseEvent {
                kind: input.kind.into(), x: input.x, y: input.y, button: input.button.map(Into::into),
                clicks: discrete.then_some(input.clicks), modifiers: input.modifiers,
                dx: wheel.then_some(input.dx), dy: wheel.then_some(input.dy),
            },
            core::input::validate_mouse,
            core::AttachInput::Mouse,
        )
    };
    fn key(input: KeyInput) -> Result<(), CoreError> => |this| {
        let (code, key) = core::keymap::resolve(
            input.code.as_deref(), input.mac_key_code, input.hid_usage, &input.key,
        );
        this.send_validated(
            wire::KeyEvent {
                kind: input.kind.into(), code, key, text: input.text,
                modifiers: input.modifiers, repeat: input.repeat,
            },
            core::input::validate_key,
            core::AttachInput::Key,
        )
    };
    fn ime(input: ImeInput) -> Result<(), CoreError> => |this| this.send_validated(
        wire::ImeEvent { op: input.op.into(), text: input.text, selection: input.selection, replacement: input.replacement },
        core::input::validate_ime,
        core::AttachInput::Ime,
    );
    fn nav(op: NavOp, url: Option<String>) -> Result<(), CoreError> => |this| this.send_validated(
        wire::NavCommand { op: op.into(), url }, core::input::validate_nav, core::AttachInput::Nav,
    );
    fn resize(viewport: RemoteViewport) -> Result<(), CoreError> => |this|
        this.send_validated(viewport, core::input::validate_viewport, core::AttachInput::Resize);
    fn set_viewport(request: Option<RemoteViewportRequest>) -> Result<(), CoreError> => |this| {
        let request = request.map(|r| core::ViewportRequest { viewport: r.viewport, mobile: r.mobile.into() });
        if let Some(r) = &request {
            core::input::validate_viewport(&r.viewport).map_err(|e| invalid_input(&e))?;
        }
        this.send(core::AttachInput::SetViewport(request));
        Ok(())
    };
    fn edit(op: RemoteEditOp, text: Option<String>) -> Result<(), CoreError> => |this| this.send_validated(
        wire::EditCommand { op: op.into(), text }, core::input::validate_edit, core::AttachInput::Edit,
    );
    fn touch(input: TouchInput) -> Result<(), CoreError> => |this| this.send_validated(
        wire::TouchEvent {
            kind: input.kind.into(), id: input.id, x: input.x, y: input.y,
            radius: input.radius, pressure: input.pressure, modifiers: input.modifiers,
        },
        core::input::validate_touch,
        core::AttachInput::Touch,
    );
    fn take_control() -> () => |this| this.send(core::AttachInput::TakeControl);
    fn release_control() -> () => |this| this.send(core::AttachInput::ReleaseControl);
    fn reply_dialog(id: String, accept: bool, text: Option<String>) -> () => |this|
        this.send(core::AttachInput::DialogReply(wire::DialogReply { id, accept, text }));
    fn update_settings(update: RemoteBrowserSettingsUpdate) -> () => |this|
        this.send(core::AttachInput::UpdateSettings(update.into()));
});

pub(super) fn spawn(
    host: Host,
    sessions: Arc<Sessions>,
    transport: Option<Arc<dyn WebSocketTransport>>,
    target: Target,
    listener: Arc<dyn RemoteBrowserListener>,
    seed: u64,
) -> Arc<RemoteBrowserDriver> {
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
    let ((tx, rx), (wake, mut woken)) = (mpsc::unbounded(), mpsc::unbounded());
    let video = Arc::new(VideoPipe {
        queue: Mutex::new(core::VideoQueue::new(VIDEO_QUEUE_FRAMES)),
        armed: AtomicBool::new(false),
        wake,
    });
    let attach = Loop {
        machine,
        sessions,
        io: SocketIo::new(host.clone()),
        transport,
        listener: Arc::clone(&listener),
        target,
        tx: tx.clone(),
        video: Arc::clone(&video),
        state_dirty: false,
    };
    let pipe = Arc::downgrade(&video);
    host.spawn(async move {
        while woken.next().await.is_some() {
            let Some(pipe) = pipe.upgrade() else { return };
            pipe.armed.store(false, Ordering::Release);
            loop {
                let frame = lock(&pipe.queue).pop();
                let Some(frame) = frame else { break };
                listener.on_video(frame);
            }
        }
    });
    host.spawn(attach.run(rx));
    Arc::new(RemoteBrowserDriver { tx })
}
