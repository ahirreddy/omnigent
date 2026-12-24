//! Remote agent browser.
//!
//! Records mirroring `omnigent_core::remote_browser`, the tab REST calls, the key and viewport
//! helpers, and [`RemoteBrowserDriver`], which runs the core's `RemoteBrowserAttach` machine
//! over the host's WebSocket and timer traits. Video goes to the listener through a bounded,
//! latest-wins queue, so a slow renderer skips to the next keyframe instead of growing a
//! backlog.

use std::sync::Arc;

use omnigent_core::remote_browser as core;
pub use omnigent_core::remote_browser::viewport::match_view as remote_viewport_mobile;
pub use omnigent_core::remote_browser::{
    BrowserBackend as RemoteBrowserBackend, BrowserProfile as RemoteBrowserProfile,
    BrowserTab as RemoteBrowserTab, ChromePage as ChromeBrowserPage,
    ChromeState as ChromeBrowserState, ChromeTabAction as ChromeBrowserAction,
    ClosedReason as RemoteBrowserClosedReason, CursorImage as RemoteCursorImage,
    ParameterSets as H264ParameterSets, Placement as RemotePlacement, VideoFrame,
    fit_to_window as remote_viewport_fit, place as remote_viewport_placement,
};
use omnigent_protocol::remote_browser as wire;
pub use omnigent_protocol::remote_browser::{
    CreatedBy as TabCreator, DialogKind as RemoteDialogKind, DialogOpened as RemoteBrowserDialog,
    Handoff as RemoteBrowserHandoff, NavState as RemoteBrowserNav, Owner as ControlOwner,
    Rect as RemoteRect, ScrollMetrics as RemoteScrollMetrics, SelectionState as RemoteSelection,
    Stats as RemoteBrowserStats, TabClosedReason as RemoteTabClosedReason, TextRange as ImeRange,
    Viewport as RemoteViewport,
};

use crate::client::ClientCore;
use crate::errors::{CoreError, error_kind_map};
use crate::macros::{mirror_enum, session_methods};

error_kind_map! {
    /// [`core::RemoteBrowserError`]'s variants, plus `InvalidInput` for input rejected before
    /// sending.
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, uniffi::Enum)]
    #[allow(
        missing_docs,
        reason = "each variant mirrors the RemoteBrowserError variant of the same name"
    )]
    pub enum RemoteBrowserErrorKind => remote_browser_kind(&core::RemoteBrowserError) {
        InvalidIdentifier { .. },
        InvalidProfile { .. },
        InvalidUrl { .. },
        InvalidRequest { .. },
        InvalidInput = _,
        NotConnected,
        Unauthorized { .. },
        Forbidden { .. },
        NotFound { .. },
        BrowserUnavailable { .. },
        RunnerUnavailable { .. },
        Rejected { .. },
        Redirected { .. },
        HttpStatus { .. },
        Transport(_),
        MalformedResponse { .. },
    }
}

pub(crate) fn remote_browser_error(error: core::RemoteBrowserError) -> CoreError {
    CoreError::RemoteBrowser {
        kind: remote_browser_kind(&error),
        requires_sign_in: error.requires_sign_in(),
        message: error.to_string(),
    }
}

fn invalid_input(error: &core::InputError) -> CoreError {
    CoreError::RemoteBrowser {
        kind: RemoteBrowserErrorKind::InvalidInput,
        requires_sign_in: false,
        message: error.to_string(),
    }
}

mirror_enum! {
    /// How an attach connects.
    pub enum RemoteBrowserMode => wire::AttachMode { View, Control }
}

fn mode_of(mode: &wire::AttachMode) -> RemoteBrowserMode {
    if *mode == wire::AttachMode::Control {
        RemoteBrowserMode::Control
    } else {
        RemoteBrowserMode::View
    }
}

/// The mode a caller with `permission_level` attaches with: `Control` for the owner (or with
/// permissions disabled), `View` otherwise.
#[must_use]
#[uniffi::export]
pub const fn remote_browser_mode(permission_level: Option<i64>) -> RemoteBrowserMode {
    if omnigent_core::terminal::can_type(permission_level) {
        RemoteBrowserMode::Control
    } else {
        RemoteBrowserMode::View
    }
}

/// Which connection holds the user's control, from this attach's point of view.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, uniffi::Enum)]
pub enum ControlHolder {
    /// No connection (the agent owns the tab, or the grace period after the holder left).
    Nobody,
    /// This attach: input is accepted.
    This,
    /// Another connection (for example the same user on another device).
    Other,
}

/// Control ownership.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct RemoteBrowserControl {
    /// Who owns the tab.
    pub owner: ControlOwner,
    /// Which connection holds the user's control.
    pub holder: ControlHolder,
    /// The controlling user.
    pub user_id: Option<String>,
    /// A pending handoff.
    pub handoff: Option<RemoteBrowserHandoff>,
    /// What an agent driving the tab does; `None` when none holds it.
    #[uniffi(default)]
    pub agent: Option<RemoteBrowserAgentActivity>,
}

/// What an agent driving a remote tab over Chrome's debugging protocol does.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, uniffi::Enum)]
pub enum RemoteBrowserAgentActivity {
    /// It acted in the last few seconds.
    Active,
    /// It holds the tab but has not acted recently.
    Idle,
}

impl From<wire::ControlState> for RemoteBrowserControl {
    fn from(control: wire::ControlState) -> Self {
        Self {
            owner: control.owner,
            holder: match control.holder {
                None => ControlHolder::Nobody,
                Some(wire::Holder::This) => ControlHolder::This,
                // An unknown holder is never this connection.
                Some(wire::Holder::Other | wire::Holder::Unknown { .. }) => ControlHolder::Other,
            },
            user_id: control.user_id,
            handoff: control.handoff,
            agent: control.agent.and_then(|agent| match agent {
                wire::AgentActivity::Active => Some(RemoteBrowserAgentActivity::Active),
                wire::AgentActivity::Idle => Some(RemoteBrowserAgentActivity::Idle),
                // A newer host's activity this client does not know shows no badge.
                wire::AgentActivity::Unknown { .. } => None,
            }),
        }
    }
}

/// The cursor to draw locally.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct RemoteBrowserCursor {
    /// A CSS `cursor` keyword; unknown ones are already mapped to `default`.
    pub keyword: String,
    /// The image when `keyword` is `custom`.
    pub custom: Option<RemoteCursorImage>,
}

mirror_enum! {
    /// The focused field's keyboard mode.
    pub enum TextInputKind <= wire::TextInputMode {
        None, Text, Tel, Url, Email, Numeric, Decimal, Search;
        fallback: Text
    }
}

/// Text input state.
#[derive(Debug, Clone, Copy, PartialEq, uniffi::Record)]
pub struct RemoteBrowserTextInput {
    /// Keyboard mode.
    pub mode: TextInputKind,
    /// Caret position.
    pub caret: Option<RemoteRect>,
}

impl From<wire::TextInputUpdate> for RemoteBrowserTextInput {
    fn from(input: wire::TextInputUpdate) -> Self {
        Self {
            mode: input.mode.into(),
            caret: input.caret_rect,
        }
    }
}

/// Whose viewport is applied (protocol v1.1).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, uniffi::Enum)]
pub enum RemoteViewportScope {
    /// The tab's own, the agent's (also any value newer than this client).
    Tab,
    /// The controlling user's; the agent's comes back when control does.
    Control,
}

mirror_enum! {
    /// Mobile emulation (protocol v1.1).
    pub enum RemoteMobileEmulation <=> wire::MobileEmulation {
        Off, Layout, Site;
        fallback: Off
    }
}

/// The viewport this client wants while it holds control (protocol v1.1).
#[derive(Debug, Clone, Copy, PartialEq, uniffi::Record)]
pub struct RemoteViewportRequest {
    /// The viewport.
    pub viewport: RemoteViewport,
    /// Mobile emulation.
    pub mobile: RemoteMobileEmulation,
}

/// The protocol v1.1 features the host announced.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, uniffi::Record)]
#[allow(
    clippy::struct_excessive_bools,
    reason = "one flag per independent protocol feature"
)]
pub struct RemoteBrowserCapabilities {
    /// Control-scoped viewports that the agent gets back.
    pub viewport_scope: bool,
    /// Mobile layout and user agent.
    pub mobile_emulation: bool,
    /// Copy, cut, paste and the other edit commands.
    pub edit: bool,
    /// Selection reports.
    pub selection: bool,
    /// Scroll reports.
    pub scroll_metrics: bool,
    /// Touch events.
    pub touch: bool,
}

mirror_enum! {
    /// An edit command (protocol v1.1).
    pub enum RemoteEditOp => wire::EditOp { Copy, Cut, Paste, SelectAll, Undo, Redo, Delete }
}

mirror_enum! {
    /// A touch point's phase (protocol v1.1).
    pub enum TouchKind => wire::TouchKind { Start, Move, End, Cancel }
}

/// One touch point in viewport CSS px (protocol v1.1).
#[derive(Debug, Clone, Copy, PartialEq, uniffi::Record)]
pub struct TouchInput {
    /// Phase.
    pub kind: TouchKind,
    /// Stable per finger.
    pub id: u32,
    /// X.
    pub x: f64,
    /// Y.
    pub y: f64,
    /// Contact radius, CSS px.
    pub radius: Option<f64>,
    /// Pressure, 0–1.
    pub pressure: Option<f64>,
    /// Modifier bits.
    pub modifiers: u32,
}

mirror_enum! {
    /// Encode quality.
    pub enum StreamQuality <=> wire::Quality { Low, Medium, High; fallback: Medium }
}

mirror_enum! {
    /// Stream codec preference.
    pub enum StreamCodec <=> wire::CodecPreference { Auto, H264, Jpeg; fallback: Auto }
}

/// Effective stream settings.
#[derive(Debug, Clone, Copy, PartialEq, uniffi::Record)]
pub struct RemoteBrowserSettings {
    /// Frame-rate cap.
    pub max_fps: u32,
    /// Quality.
    pub quality: StreamQuality,
    /// Encode scale, 0.25–1.
    pub scale: f64,
    /// Codec.
    pub codec: StreamCodec,
}

impl From<wire::Settings> for RemoteBrowserSettings {
    fn from(settings: wire::Settings) -> Self {
        Self {
            max_fps: settings.max_fps,
            quality: settings.quality.into(),
            scale: settings.scale,
            codec: settings.codec.into(),
        }
    }
}

/// Settings to change; `None` fields stay as they are.
#[derive(Debug, Clone, Copy, PartialEq, uniffi::Record)]
pub struct RemoteBrowserSettingsUpdate {
    /// Frame-rate cap (control mode).
    pub max_fps: Option<u32>,
    /// Quality (control mode).
    pub quality: Option<StreamQuality>,
    /// Encode scale (control mode).
    pub scale: Option<f64>,
    /// Codec (control mode).
    pub codec: Option<StreamCodec>,
    /// Per-connection stats for a debug HUD (any mode).
    pub stats: Option<bool>,
}

impl From<RemoteBrowserSettingsUpdate> for wire::SettingsUpdate {
    fn from(update: RemoteBrowserSettingsUpdate) -> Self {
        Self {
            max_fps: update.max_fps,
            quality: update.quality.map(Into::into),
            scale: update.scale,
            codec: update.codec.map(Into::into),
            stats: update.stats,
        }
    }
}

/// A failure that stops the attach until it is started again.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum RemoteBrowserFailure {
    /// Sign in again.
    AuthenticationRequired {
        /// Detail.
        detail: String,
    },
    /// Not allowed to attach in `mode`; after a denied `Control`, a `View` attach may work.
    AccessDenied {
        /// Detail.
        detail: String,
        /// The denied mode.
        mode: RemoteBrowserMode,
    },
    /// The server's relay failed.
    ServerError {
        /// The reason.
        reason: String,
    },
    /// No server replica could reach the tab's host.
    WrongReplica,
    /// The host speaks another protocol version: update the app or the host.
    ProtocolUnsupported {
        /// Detail.
        detail: String,
    },
    /// One side broke the protocol.
    ProtocolViolation {
        /// The close code.
        code: u16,
        /// The reason.
        reason: String,
    },
    /// The reconnect budget ran out; foreground or start again to retry.
    ReconnectBudgetExhausted {
        /// Why the last attempt ended.
        last: CoreError,
        /// Attempts made.
        attempts: u32,
    },
    /// A failure retrying cannot fix.
    Unrecoverable {
        /// Why.
        error: CoreError,
    },
}

/// The attach connection state.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum RemoteBrowserConnection {
    /// Never started.
    Idle,
    /// The first attempt is in flight.
    Connecting,
    /// Streaming.
    Attached {
        /// The mode the host granted.
        mode: RemoteBrowserMode,
    },
    /// The connection was lost; another attempt is pending or in flight.
    Reconnecting {
        /// Why the last attempt ended.
        reason: CoreError,
        /// Consecutive failed attempts.
        failures: u32,
        /// The wait before the next attempt, in ms.
        delay_ms: u64,
    },
    /// Ended on purpose.
    Closed {
        /// Why.
        reason: RemoteBrowserClosedReason,
    },
    /// Stopped by the app.
    Stopped,
    /// A failure.
    Failed {
        /// The failure.
        failure: RemoteBrowserFailure,
        /// For display.
        message: String,
        /// The user must sign in again.
        requires_sign_in: bool,
    },
}

impl From<core::ConnectionState> for RemoteBrowserConnection {
    fn from(state: core::ConnectionState) -> Self {
        use core::ConnectionState as S;
        match state {
            S::Idle => Self::Idle,
            S::Connecting => Self::Connecting,
            S::Attached { mode } => Self::Attached {
                mode: mode_of(&mode),
            },
            S::Reconnecting {
                reason,
                failures,
                delay_ms,
            } => Self::Reconnecting {
                reason: reason.into(),
                failures,
                delay_ms,
            },
            S::Closed { reason } => Self::Closed { reason },
            S::Stopped => Self::Stopped,
            S::Failed { error } => Self::Failed {
                message: error.to_string(),
                requires_sign_in: error.requires_sign_in(),
                failure: failure(error),
            },
        }
    }
}

fn failure(error: core::AttachFailure) -> RemoteBrowserFailure {
    use core::AttachFailure as F;
    match error {
        F::AuthenticationRequired { detail } => {
            RemoteBrowserFailure::AuthenticationRequired { detail }
        }
        F::AccessDenied { detail, mode } => RemoteBrowserFailure::AccessDenied {
            detail,
            mode: mode_of(&mode),
        },
        F::ServerError { reason } => RemoteBrowserFailure::ServerError { reason },
        F::WrongReplica => RemoteBrowserFailure::WrongReplica,
        F::ProtocolUnsupported { detail } => RemoteBrowserFailure::ProtocolUnsupported { detail },
        F::ProtocolViolation { code, reason } => {
            RemoteBrowserFailure::ProtocolViolation { code, reason }
        }
        F::ReconnectBudgetExhausted { last, attempts } => {
            RemoteBrowserFailure::ReconnectBudgetExhausted {
                last: last.into(),
                attempts,
            }
        }
        F::Unrecoverable(error) => RemoteBrowserFailure::Unrecoverable {
            error: error.into(),
        },
    }
}

/// A direct Sandbox viewer. Only a session identifier crosses the phone relay.
#[uniffi::export(with_foreign)]
pub trait SandboxChromeTransport: Send + Sync {
    /// Starts resolving the authenticated session and opening its private Chrome stream.
    ///
    /// # Errors
    ///
    /// The host transport is unavailable.
    fn open_sandbox_chrome(
        &self,
        session_id: String,
        account_id: String,
        sink: Arc<crate::host::MessageSink>,
    ) -> Result<Arc<dyn crate::host::WebSocketHandle>, crate::http::TransportError>;
}

/// A self-contained frame from headless Chrome.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ChromeBrowserFrame {
    /// CSS width.
    pub width: u32,
    /// CSS height.
    pub height: u32,
    /// Encoded JPEG.
    pub jpeg: Vec<u8>,
}

/// Everything the tab view shows, sent whole on every change.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct RemoteBrowserSnapshot {
    /// Page controls on the session-scoped Chrome stream.
    pub chrome: Option<ChromeBrowserState>,
    /// The connection.
    pub connection: RemoteBrowserConnection,
    /// The mode the host granted, once attached.
    pub mode: Option<RemoteBrowserMode>,
    /// The tab's profile.
    pub profile: Option<String>,
    /// The host build.
    pub host_version: Option<String>,
    /// Navigation.
    pub nav: Option<RemoteBrowserNav>,
    /// Control ownership.
    pub control: Option<RemoteBrowserControl>,
    /// The user asked for control and has not handed it back (it is re-taken after a
    /// reconnect during the host's grace period).
    pub wants_control: bool,
    /// The cursor.
    pub cursor: RemoteBrowserCursor,
    /// Text input.
    pub text_input: RemoteBrowserTextInput,
    /// The viewport.
    pub viewport: Option<RemoteViewport>,
    /// Whose viewport is applied.
    pub viewport_scope: RemoteViewportScope,
    /// Mobile emulation.
    pub mobile: RemoteMobileEmulation,
    /// The agent's viewport while the controlling user's is applied.
    pub agent_viewport: Option<RemoteViewport>,
    /// The page's selection or caret, while reported.
    pub selection: Option<RemoteSelection>,
    /// The page's scroll metrics, while reported.
    pub scroll: Option<RemoteScrollMetrics>,
    /// The protocol v1.1 features the host announced.
    pub capabilities: RemoteBrowserCapabilities,
    /// Stream codecs the current host advertised.
    pub codecs: Vec<String>,
    /// Effective settings.
    pub settings: Option<RemoteBrowserSettings>,
    /// The latest stats, while requested.
    pub stats: Option<RemoteBrowserStats>,
    /// Open JS dialogs, oldest first.
    pub dialogs: Vec<RemoteBrowserDialog>,
}

mirror_enum! {
    /// Which JPEG.
    pub enum StillKind => wire::StillKind { Still, Thumbnail }
}

/// A JPEG from the host.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct StillImage {
    /// Still or thumbnail.
    pub kind: StillKind,
    /// Host capture time, µs.
    pub pts_us: u64,
    /// The JPEG.
    pub jpeg: Vec<u8>,
}

mirror_enum! {
    /// Why the renderer asks for a keyframe.
    pub enum KeyframeReason => wire::KeyframeReason { DecoderError, Flush, Gap, User }
}

mirror_enum! {
    /// A mouse event's kind.
    pub enum MouseKind => wire::MouseKind { Move, Down, Up, Wheel, Leave }
}

mirror_enum! {
    /// A mouse button.
    pub enum MouseButton => wire::MouseButton { Left, Middle, Right }
}

/// Mouse input in viewport CSS px. `modifiers` uses the protocol bits: 1 shift, 2 ctrl, 4 alt,
/// 8 meta, 16 caps lock, 32 num lock, 64/128/256 left/middle/right button down.
#[derive(Debug, Clone, Copy, PartialEq, uniffi::Record)]
pub struct MouseInput {
    /// Kind.
    pub kind: MouseKind,
    /// X.
    pub x: f64,
    /// Y.
    pub y: f64,
    /// Button, required for `Down` and `Up`.
    pub button: Option<MouseButton>,
    /// Click count 1–3 for `Down` and `Up`; ignored otherwise.
    pub clicks: u8,
    /// Modifier and button bits.
    pub modifiers: u32,
    /// Wheel x delta, CSS px.
    pub dx: f64,
    /// Wheel y delta, CSS px; positive scrolls the content down.
    pub dy: f64,
}

mirror_enum! {
    /// A key event's kind.
    pub enum KeyKind => wire::KeyKind { RawKeyDown, KeyUp, Char }
}

/// Key input. Rust resolves the DOM `code` from `code`, else `mac_key_code`, else `hid_usage`,
/// and replaces an unusable `key` (empty, a control or function-key character) with the named
/// key.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct KeyInput {
    /// Kind.
    pub kind: KeyKind,
    /// `NSEvent.keyCode` (macOS).
    pub mac_key_code: Option<u16>,
    /// `UIKey.keyCode` HID usage (iOS hardware keyboards).
    pub hid_usage: Option<u32>,
    /// A DOM `code`, when already known.
    pub code: Option<String>,
    /// DOM `key` (for example `charactersIgnoringModifiers`).
    pub key: String,
    /// Text to insert, required for `Char`.
    pub text: Option<String>,
    /// Modifier bits.
    pub modifiers: u32,
    /// Auto-repeat.
    pub repeat: bool,
}

mirror_enum! {
    /// An IME operation.
    pub enum ImeOp => wire::ImeOp { SetComposition, Commit, Finish, Cancel }
}

/// IME input.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ImeInput {
    /// Operation.
    pub op: ImeOp,
    /// Marked or committed text (required for `SetComposition` and `Commit`).
    pub text: Option<String>,
    /// Selection within `text`.
    pub selection: Option<ImeRange>,
    /// Range of the field to replace.
    pub replacement: Option<ImeRange>,
}

mirror_enum! {
    /// A navigation command.
    pub enum NavOp => wire::NavOp { Navigate, Back, Forward, Reload, Stop }
}

/// The DOM `code` of a macOS virtual key code.
#[must_use]
#[uniffi::export]
pub fn dom_code_for_mac_key_code(key_code: u16) -> Option<String> {
    core::keymap::dom_code_for_mac(key_code).map(str::to_owned)
}

/// The DOM `code` of a USB HID keyboard usage (bare id or `0x0007_xxxx`).
#[must_use]
#[uniffi::export]
pub fn dom_code_for_hid_usage(usage: u32) -> Option<String> {
    core::keymap::dom_code_for_hid(usage).map(str::to_owned)
}

/// A notice from an attach.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct RemoteBrowserNotice {
    /// Plain-language text when `user_facing`, else a diagnostic for the log.
    pub message: String,
    /// Something the user can act on (a page that failed to load, a read-only view, an
    /// unsupported action); everything else belongs in the log only.
    pub user_facing: bool,
}

/// Receives one attach's output on background threads. `on_state`, `on_still`, `on_closed`
/// and `on_notice` arrive in order; `on_video` runs on its own task, in order among video
/// frames. Implementations must return quickly and hop to their own executor.
#[uniffi::export(with_foreign)]
pub trait RemoteBrowserListener: Send + Sync {
    /// The connection or tab state changed.
    fn on_state(&self, snapshot: RemoteBrowserSnapshot);
    /// A video frame to decode.
    fn on_video(&self, frame: VideoFrame);
    /// A Chrome frame. A slow decoder may skip directly to the newest one.
    fn on_chrome_frame(&self, frame: ChromeBrowserFrame);
    /// A JPEG still or thumbnail.
    fn on_still(&self, still: StillImage);
    /// The tab ended (after `on_state` reports `Closed`).
    fn on_closed(&self, reason: Option<RemoteTabClosedReason>);
    /// Something to show or log: unknown or malformed frames, host errors, dropped input.
    fn on_notice(&self, notice: RemoteBrowserNotice);
    /// Text the page copied or cut, for the local pasteboard (protocol v1.1).
    fn on_clipboard(&self, op: RemoteEditOp, text: String);
}

#[path = "remote_browser_driver.rs"]
mod driver;

pub use driver::RemoteBrowserDriver;

session_methods! {
    /// Every remote browser tab of `session_id`, oldest first.
    async fn list_remote_browsers(session_id: String) -> Vec<RemoteBrowserTab>
        => err(remote_browser_error) |s| s.list_remote_browsers(&session_id);
    /// Opens a remote browser tab at `url` (or a blank page) in `profile` (or `default`).
    async fn create_remote_browser(
        session_id: String,
        url: Option<String>,
        profile: Option<String>,
    ) -> RemoteBrowserTab
        => err(remote_browser_error) |s| s.create_remote_browser(&session_id, url.as_deref(), profile.as_deref());
    /// The browser profiles on `session_id`'s machine (`default` only on older servers).
    async fn list_remote_browser_profiles(session_id: String) -> Vec<RemoteBrowserProfile>
        => err(remote_browser_error) |s| s.list_remote_browser_profiles(&session_id);
    /// Whether the server offers remote browser tabs.
    async fn remote_browsers_offered() -> bool => |s| s.remote_browsers_offered();
    /// The server's preferred remote browser protocol, if supported.
    async fn remote_browser_backend() -> Option<RemoteBrowserBackend> => |s| s.remote_browser_backend();
    /// Online managed hosts, for the Sandbox browser option.
    async fn sandbox_chrome_host_ids(provider: String) -> Vec<String>
        => |s| s.sandbox_chrome_host_ids(&provider);
    /// Check the session and resolve its Sandbox on the authenticated Mac before each launch.
    async fn sandbox_chrome_host(
        session_id: String,
        account_id: String,
        provider: String,
    ) -> Option<String> => |s| s.sandbox_chrome_host(&session_id, &account_id, &provider);
}

#[uniffi::export]
impl ClientCore {
    /// Closes a remote browser tab. Returns `false` when it was already gone.
    ///
    /// # Errors
    ///
    /// [`CoreError::RemoteBrowser`].
    pub async fn delete_remote_browser(
        &self,
        session_id: String,
        tab_id: String,
    ) -> Result<bool, CoreError> {
        self.sessions()
            .delete_remote_browser(&session_id, &tab_id)
            .await
            .map(|outcome| outcome == core::DeleteOutcome::Deleted)
            .map_err(remote_browser_error)
    }

    /// A private, session-scoped Sandbox Chrome viewer.
    pub fn sandbox_chrome_attach(
        &self,
        session_id: String,
        transport: Arc<dyn SandboxChromeTransport>,
        listener: Arc<dyn RemoteBrowserListener>,
    ) -> Arc<RemoteBrowserDriver> {
        self.browser_driver(
            session_id,
            None,
            RemoteBrowserMode::Control,
            None,
            Some(transport),
            listener,
        )
    }

    /// A session's Chrome viewer, idle until `start`.
    pub fn chrome_browser_attach(
        &self,
        session_id: String,
        mode: RemoteBrowserMode,
        host_id: Option<String>,
        listener: Arc<dyn RemoteBrowserListener>,
    ) -> Arc<RemoteBrowserDriver> {
        self.browser_driver(session_id, None, mode, host_id, None, listener)
    }

    /// An attach driver for `tab_id` of `session_id`, idle until `start`. `host_id` routes the
    /// socket on sharded deployments.
    pub fn remote_browser_attach(
        &self,
        session_id: String,
        tab_id: String,
        mode: RemoteBrowserMode,
        host_id: Option<String>,
        listener: Arc<dyn RemoteBrowserListener>,
    ) -> Arc<RemoteBrowserDriver> {
        self.browser_driver(session_id, Some(tab_id), mode, host_id, None, listener)
    }
}

impl ClientCore {
    fn browser_driver(
        &self,
        session_id: String,
        tab_id: Option<String>,
        mode: RemoteBrowserMode,
        host_id: Option<String>,
        sandbox: Option<Arc<dyn SandboxChromeTransport>>,
        listener: Arc<dyn RemoteBrowserListener>,
    ) -> Arc<RemoteBrowserDriver> {
        driver::spawn(
            self.inner.host.clone(),
            Arc::clone(&self.inner.sessions),
            self.inner.sockets.clone(),
            driver::Target {
                session_id,
                tab_id,
                sandbox,
                options: core::AttachOptions {
                    mode: mode.into(),
                    slice_key: host_id,
                },
            },
            listener,
            self.unix_ms(),
        )
    }
}
