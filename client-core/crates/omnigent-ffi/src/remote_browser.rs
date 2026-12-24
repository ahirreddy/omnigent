//! Remote agent browser records, tab REST calls, browser actions, and attach driver exports.

use std::sync::Arc;

pub use omnigent_core::browser::{BrowserActionClaim, BrowserActionDelivery};
pub use omnigent_core::browser_target::BrowserTarget;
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
use serde_json::Value;

use crate::client::ClientCore;
use crate::errors::{CoreError, error_kind_map};
use crate::host::{HttpRequest, MessageSink, TransportError, WebSocketHandle};
use crate::macros::{export_fns, ffi_records, mirror_enum, session_methods};

#[path = "remote_browser_driver.rs"]
pub(crate) mod driver;
pub use driver::RemoteBrowserDriver;

error_kind_map! {
    /// `RemoteBrowserError` variants plus client-side `InvalidInput`.
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, uniffi::Enum)]
    pub enum RemoteBrowserErrorKind => remote_browser_kind(&core::RemoteBrowserError) {
        InvalidIdentifier { .. }, InvalidProfile { .. }, InvalidUrl { .. }, InvalidRequest { .. },
        InvalidInput = _, NotConnected, Unauthorized { .. }, Forbidden { .. }, NotFound { .. },
        BrowserUnavailable { .. }, RunnerUnavailable { .. }, Rejected { .. }, Redirected { .. },
        HttpStatus { .. }, Transport(_), MalformedResponse { .. },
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
mirror_enum! {
    /// Focused field keyboard mode.
    pub enum TextInputKind <= wire::TextInputMode {
        None, Text, Tel, Url, Email, Numeric, Decimal, Search; fallback: Text
    }
}
mirror_enum! {
    /// Mobile emulation mode.
    pub enum RemoteMobileEmulation <=> wire::MobileEmulation { Off, Layout, Site; fallback: Off }
}
mirror_enum! {
    /// Remote edit command.
    pub enum RemoteEditOp => wire::EditOp { Copy, Cut, Paste, SelectAll, Undo, Redo, Delete }
}
mirror_enum! {
    /// Touch point phase.
    pub enum TouchKind => wire::TouchKind { Start, Move, End, Cancel }
}
mirror_enum! {
    /// Stream encode quality.
    pub enum StreamQuality <=> wire::Quality { Low, Medium, High; fallback: Medium }
}
mirror_enum! {
    /// Stream codec preference.
    pub enum StreamCodec <=> wire::CodecPreference { Auto, H264, Jpeg; fallback: Auto }
}
mirror_enum! {
    /// Still JPEG kind.
    pub enum StillKind => wire::StillKind { Still, Thumbnail }
}
mirror_enum! {
    /// Keyframe request reason.
    pub enum KeyframeReason => wire::KeyframeReason { DecoderError, Flush, Gap, User }
}
mirror_enum! {
    /// Mouse event kind.
    pub enum MouseKind => wire::MouseKind { Move, Down, Up, Wheel, Leave }
}
mirror_enum! {
    /// Mouse button.
    pub enum MouseButton => wire::MouseButton { Left, Middle, Right }
}
mirror_enum! {
    /// Keyboard event kind.
    pub enum KeyKind => wire::KeyKind { RawKeyDown, KeyUp, Char }
}
mirror_enum! {
    /// IME operation kind.
    pub enum ImeOp => wire::ImeOp { SetComposition, Commit, Finish, Cancel }
}
mirror_enum! {
    /// Navigation command kind.
    pub enum NavOp => wire::NavOp { Navigate, Back, Forward, Reload, Stop }
}

fn mode_of(mode: &wire::AttachMode) -> RemoteBrowserMode {
    if *mode == wire::AttachMode::Control {
        RemoteBrowserMode::Control
    } else {
        RemoteBrowserMode::View
    }
}

/// Which connection holds user control relative to this attach.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, uniffi::Enum)]
#[allow(
    missing_docs,
    reason = "variants mirror remote browser control holder states"
)]
pub enum ControlHolder {
    Nobody,
    This,
    Other,
}

/// Activity state of an agent driving a remote tab.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, uniffi::Enum)]
#[allow(missing_docs, reason = "variants mirror remote browser agent activity")]
pub enum RemoteBrowserAgentActivity {
    Active,
    Idle,
}

/// Whose viewport is currently applied.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, uniffi::Enum)]
#[allow(missing_docs, reason = "variants mirror viewport scope")]
pub enum RemoteViewportScope {
    Tab,
    Control,
}

/// Fatal failure stopping a remote browser attach until restarted.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
#[allow(missing_docs, reason = "variants mirror core AttachFailure")]
pub enum RemoteBrowserFailure {
    AuthenticationRequired {
        detail: String,
    },
    AccessDenied {
        detail: String,
        mode: RemoteBrowserMode,
    },
    ServerError {
        reason: String,
    },
    WrongReplica,
    ProtocolUnsupported {
        detail: String,
    },
    ProtocolViolation {
        code: u16,
        reason: String,
    },
    ReconnectBudgetExhausted {
        last: CoreError,
        attempts: u32,
    },
    Unrecoverable {
        error: CoreError,
    },
}

/// Remote browser attach connection state.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
#[allow(missing_docs, reason = "variants mirror core ConnectionState")]
pub enum RemoteBrowserConnection {
    Idle,
    Connecting,
    Attached {
        mode: RemoteBrowserMode,
    },
    Reconnecting {
        reason: CoreError,
        failures: u32,
        delay_ms: u64,
    },
    Closed {
        reason: RemoteBrowserClosedReason,
    },
    Stopped,
    Failed {
        failure: RemoteBrowserFailure,
        message: String,
        requires_sign_in: bool,
    },
}

ffi_records! {
    /// Control ownership state for a remote browser tab.
    pub struct RemoteBrowserControl {
        owner: ControlOwner, holder: ControlHolder, user_id: Option<String>,
        handoff: Option<RemoteBrowserHandoff>,
        #[uniffi(default)] agent: Option<RemoteBrowserAgentActivity>,
    }
    /// Cursor keyword and optional custom cursor image.
    [Clone, PartialEq]
    pub struct RemoteBrowserCursor { keyword: String, custom: Option<RemoteCursorImage> }
    /// Focused text-input state and caret rectangle.
    [Clone, Copy, PartialEq]
    pub struct RemoteBrowserTextInput { mode: TextInputKind, caret: Option<RemoteRect> }
    /// Desired control-scoped viewport and mobile emulation settings.
    [Clone, Copy, PartialEq]
    pub struct RemoteViewportRequest { viewport: RemoteViewport, mobile: RemoteMobileEmulation }
    /// Protocol v1.1 capabilities advertised by the host.
    [Clone, Copy, PartialEq, Eq, Hash]
    pub struct RemoteBrowserCapabilities {
        viewport_scope: bool, mobile_emulation: bool, edit: bool,
        selection: bool, scroll_metrics: bool, touch: bool,
    }
    /// One touch point in viewport CSS pixels.
    [Clone, Copy, PartialEq]
    pub struct TouchInput {
        kind: TouchKind, id: u32, x: f64, y: f64,
        radius: Option<f64>, pressure: Option<f64>, modifiers: u32,
    }
    /// Effective remote stream encoding settings.
    [Clone, Copy, PartialEq]
    pub struct RemoteBrowserSettings {
        max_fps: u32, quality: StreamQuality, scale: f64, codec: StreamCodec,
    }
    /// Partial update to remote stream settings.
    [Clone, Copy, PartialEq]
    pub struct RemoteBrowserSettingsUpdate {
        max_fps: Option<u32>, quality: Option<StreamQuality>, scale: Option<f64>,
        codec: Option<StreamCodec>, stats: Option<bool>,
    }
    /// One JPEG frame from headless Chrome.
    [Clone, PartialEq, Eq]
    pub struct ChromeBrowserFrame { width: u32, height: u32, jpeg: Vec<u8> }
    /// Full tab view snapshot delivered on every state change.
    [Clone, PartialEq]
    pub struct RemoteBrowserSnapshot {
        chrome: Option<ChromeBrowserState>, connection: RemoteBrowserConnection,
        mode: Option<RemoteBrowserMode>, profile: Option<String>, host_version: Option<String>,
        nav: Option<RemoteBrowserNav>, control: Option<RemoteBrowserControl>, wants_control: bool,
        cursor: RemoteBrowserCursor, text_input: RemoteBrowserTextInput,
        viewport: Option<RemoteViewport>, viewport_scope: RemoteViewportScope,
        mobile: RemoteMobileEmulation, agent_viewport: Option<RemoteViewport>,
        selection: Option<RemoteSelection>, scroll: Option<RemoteScrollMetrics>,
        capabilities: RemoteBrowserCapabilities, codecs: Vec<String>,
        settings: Option<RemoteBrowserSettings>, stats: Option<RemoteBrowserStats>,
        dialogs: Vec<RemoteBrowserDialog>,
    }
    /// A JPEG still or thumbnail frame from the host.
    [Clone, PartialEq, Eq]
    pub struct StillImage { kind: StillKind, pts_us: u64, jpeg: Vec<u8> }
    /// Mouse input in viewport CSS pixels.
    [Clone, Copy, PartialEq]
    pub struct MouseInput {
        kind: MouseKind, x: f64, y: f64, button: Option<MouseButton>,
        clicks: u8, modifiers: u32, dx: f64, dy: f64,
    }
    /// Keyboard input resolved to DOM `code` and `key`.
    [Clone, PartialEq, Eq]
    pub struct KeyInput {
        kind: KeyKind, mac_key_code: Option<u16>, hid_usage: Option<u32>, code: Option<String>,
        key: String, text: Option<String>, modifiers: u32, repeat: bool,
    }
    /// IME composition or commit input.
    [Clone, PartialEq, Eq]
    pub struct ImeInput {
        op: ImeOp, text: Option<String>, selection: Option<ImeRange>, replacement: Option<ImeRange>,
    }
    /// User-facing or diagnostic notice from an attach.
    pub struct RemoteBrowserNotice { message: String, user_facing: bool }
    /// One agent browser action requested by the server.
    pub struct BrowserActionRequest {
        session_id: String, action_id: String, action: String, args_json: String,
    }
}

/// Direct transport for opening a session-scoped Sandbox Chrome stream.
#[uniffi::export(with_foreign)]
pub trait SandboxChromeTransport: Send + Sync {
    /// Opens the private Chrome stream for `session_id` under `account_id`.
    ///
    /// # Errors
    ///
    /// Returns [`TransportError`] if unavailable.
    fn open_sandbox_chrome(
        &self,
        session_id: String,
        account_id: String,
        sink: Arc<MessageSink>,
    ) -> Result<Arc<dyn WebSocketHandle>, TransportError>;
}

/// Receives state snapshots, frames, stills, notices, and clipboard events for one attach.
#[uniffi::export(with_foreign)]
pub trait RemoteBrowserListener: Send + Sync {
    /// Delivers an updated tab snapshot.
    fn on_state(&self, snapshot: RemoteBrowserSnapshot);
    /// Delivers a video frame to decode.
    fn on_video(&self, frame: VideoFrame);
    /// Delivers a headless Chrome JPEG frame.
    fn on_chrome_frame(&self, frame: ChromeBrowserFrame);
    /// Delivers a JPEG still or thumbnail.
    fn on_still(&self, still: StillImage);
    /// Reports that the remote tab ended.
    fn on_closed(&self, reason: Option<RemoteTabClosedReason>);
    /// Delivers a user-facing or diagnostic notice.
    fn on_notice(&self, notice: RemoteBrowserNotice);
    /// Delivers copied or cut page text for the local clipboard.
    fn on_clipboard(&self, op: RemoteEditOp, text: String);
}

impl From<wire::ControlState> for RemoteBrowserControl {
    fn from(control: wire::ControlState) -> Self {
        Self {
            owner: control.owner,
            holder: match control.holder {
                None => ControlHolder::Nobody,
                Some(wire::Holder::This) => ControlHolder::This,
                Some(wire::Holder::Other | wire::Holder::Unknown { .. }) => ControlHolder::Other,
            },
            user_id: control.user_id,
            handoff: control.handoff,
            agent: control.agent.and_then(|agent| match agent {
                wire::AgentActivity::Active => Some(RemoteBrowserAgentActivity::Active),
                wire::AgentActivity::Idle => Some(RemoteBrowserAgentActivity::Idle),
                wire::AgentActivity::Unknown { .. } => None,
            }),
        }
    }
}

impl From<wire::TextInputUpdate> for RemoteBrowserTextInput {
    fn from(input: wire::TextInputUpdate) -> Self {
        Self {
            mode: input.mode.into(),
            caret: input.caret_rect,
        }
    }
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

impl From<omnigent_core::reducer::BrowserActionRequest> for BrowserActionRequest {
    fn from(request: omnigent_core::reducer::BrowserActionRequest) -> Self {
        Self {
            args_json: Value::Object(request.args).to_string(),
            session_id: request.session_id,
            action_id: request.action_id,
            action: request.action,
        }
    }
}

export_fns! {
    /// Returns the attach mode allowed for `permission_level`.
    const fn remote_browser_mode(permission_level: Option<i64>) -> RemoteBrowserMode => {
        if omnigent_core::terminal::can_type(permission_level) {
            RemoteBrowserMode::Control
        } else {
            RemoteBrowserMode::View
        }
    };
    /// Maps a macOS virtual key code to its DOM `code`.
    fn dom_code_for_mac_key_code(key_code: u16) -> Option<String>
        => core::keymap::dom_code_for_mac(key_code).map(str::to_owned);
    /// Maps a USB HID keyboard usage to its DOM `code`.
    fn dom_code_for_hid_usage(usage: u32) -> Option<String>
        => core::keymap::dom_code_for_hid(usage).map(str::to_owned);
}

session_methods! {
    /// Lists remote browser tabs for `session_id`.
    fwd list_remote_browsers(session_id: String = r) -> Vec<RemoteBrowserTab> => err(remote_browser_error);
    /// Opens a remote browser tab in `session_id`.
    fwd create_remote_browser(
        session_id: String = r,
        url: Option<String> = d,
        profile: Option<String> = d,
    ) -> RemoteBrowserTab => err(remote_browser_error);
    /// Lists browser profiles available on `session_id`'s host.
    fwd list_remote_browser_profiles(session_id: String = r) -> Vec<RemoteBrowserProfile>
        => err(remote_browser_error);
    /// Returns whether the server offers remote browser tabs.
    fwd remote_browsers_offered() -> bool;
    /// Returns the server's preferred remote browser backend.
    fwd remote_browser_backend() -> Option<RemoteBrowserBackend>;
    /// Lists online managed host ids for Sandbox Chrome.
    fwd sandbox_chrome_host_ids(provider: String = r) -> Vec<String>;
    /// Resolves the Sandbox Chrome host for `session_id`.
    fwd sandbox_chrome_host(
        session_id: String = r,
        account_id: String = r,
        provider: String = r,
    ) -> Option<String>;
    /// Claims an agent browser action for `session_id`.
    fwd claim_browser_action(session_id: String = r, action_id: String = r) -> BrowserActionClaim;
    /// Configures legacy native browser relay advertisement.
    fn set_native_browser_relay(advanced: bool) -> () => |s| s.set_native_browser_relay(advanced);
    /// Reads the browser target label of `session_id`.
    fwd browser_target(session_id: String = r) -> BrowserTarget;
    /// Sets the browser target of `session_id`.
    fwd set_browser_target(session_id: String = r, target: BrowserTarget) -> ();
}

#[uniffi::export]
impl ClientCore {
    /// Closes a remote browser tab; returns `false` if already gone.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError::RemoteBrowser`].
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

    /// Creates a private Sandbox Chrome attach driver.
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

    /// Creates a session-scoped Chrome attach driver.
    pub fn chrome_browser_attach(
        &self,
        session_id: String,
        mode: RemoteBrowserMode,
        host_id: Option<String>,
        listener: Arc<dyn RemoteBrowserListener>,
    ) -> Arc<RemoteBrowserDriver> {
        self.browser_driver(session_id, None, mode, host_id, None, listener)
    }

    /// Creates a tab-scoped remote browser attach driver.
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

    /// Returns why an advanced browser relay tool is refused, if blocked.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError::Decode`] or [`CoreError::Session`].
    pub async fn browser_relay_refusal(
        &self,
        session_id: String,
        action: String,
        args_json: String,
        advanced_enabled: bool,
    ) -> Result<Option<String>, CoreError> {
        let args = serde_json::from_str(&args_json).map_err(|error| CoreError::Decode {
            message: error.to_string(),
        })?;
        self.sessions()
            .browser_relay_refusal(&session_id, &action, &args, advanced_enabled)
            .await
            .map_err(CoreError::from)
    }

    /// Posts the JSON result object for a claimed browser action.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError::Decode`] or [`CoreError::Session`].
    pub async fn post_browser_action_result(
        &self,
        session_id: String,
        action_id: String,
        claim_token: String,
        result_json: String,
    ) -> Result<BrowserActionDelivery, CoreError> {
        let result: Value =
            serde_json::from_str(&result_json).map_err(|error| CoreError::Decode {
                message: format!("browser action result: {error}"),
            })?;
        if !result.is_object() {
            return Err(CoreError::Decode {
                message: "browser action result: not a JSON object".to_owned(),
            });
        }
        self.sessions()
            .post_browser_action_result(&session_id, &action_id, &claim_token, result)
            .await
            .map_err(CoreError::from)
    }

    /// Builds the WebSocket upgrade request for the agent `DevTools` tunnel.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError::RemoteBrowser`].
    pub fn browser_devtools_tunnel_request(
        &self,
        session_id: String,
        ticket: String,
    ) -> Result<HttpRequest, CoreError> {
        self.sessions()
            .browser_devtools_tunnel_request(&session_id, &ticket)
            .map_err(remote_browser_error)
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
