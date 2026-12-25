//! JSON control messages (design doc section 5.4).

use serde::de::DeserializeOwned;
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};

use crate::wire_enum::{eq_structs, pub_enums, pub_structs, wire_enum, wire_structs};

/// The protocol major this crate speaks.
pub const PROTOCOL_VERSION: u32 = 1;

wire_enum! {
    /// The connection's mode.
    pub enum AttachMode {
        View = "view" => "Read-only viewer (`LEVEL_READ`).",
        Control = "control" => "May take control (`LEVEL_OWNER`).",
    }
    /// Who owns a tab.
    #[cfg_attr(feature = "uniffi", derive(uniffi::Enum), uniffi(name = "ControlOwner"))]
    pub enum Owner {
        Agent = "agent" => "The agent.",
        User = "user" => "The user.",
    }
    /// Which connection holds the user's control, from this connection's point of view.
    pub enum Holder {
        This = "this" => "This connection.",
        Other = "other" => "Another connection.",
    }
    /// Encode quality preset.
    pub enum Quality {
        Low = "low" => "About half the default bitrate.",
        Medium = "medium" => "The default.",
        High = "high" => "About twice the default bitrate.",
    }
    /// Stream codec preference.
    pub enum CodecPreference {
        Auto = "auto" => "The host picks (H.264).",
        H264 = "h264" => "H.264.",
        Jpeg = "jpeg" => "JPEG frames (low power).",
    }
    /// The focused field's virtual keyboard mode.
    pub enum TextInputMode {
        None = "none" => "No editable field is focused.",
        Text = "text" => "Plain text.",
        Tel = "tel" => "Telephone number.",
        Url = "url" => "URL.",
        Email = "email" => "Email address.",
        Numeric = "numeric" => "Integer.",
        Decimal = "decimal" => "Decimal number.",
        Search = "search" => "Search field.",
    }
    /// A JS dialog's kind.
    #[cfg_attr(feature = "uniffi", derive(uniffi::Enum), uniffi(name = "RemoteDialogKind"))]
    pub enum DialogKind {
        Alert = "alert" => "`alert()`.",
        Confirm = "confirm" => "`confirm()`.",
        Prompt = "prompt" => "`prompt()`.",
        BeforeUnload = "beforeunload" => "`onbeforeunload`.",
        FileChooser = "file_chooser" => "`<input type=file>`.",
    }
    /// Why a tab ended.
    #[cfg_attr(feature = "uniffi", derive(uniffi::Enum), uniffi(name = "RemoteTabClosedReason"))]
    pub enum TabClosedReason {
        Closed = "closed" => "Closed by the agent, the user or the session's end.",
        Crashed = "crashed" => "The renderer crashed.",
        HostExit = "host_exit" => "The host exited.",
    }
    /// Why the control state changed.
    pub enum ControlReason {
        Take = "take" => "A connection took control.",
        Release = "release" => "The holder released control.",
        Handoff = "handoff" => "An agent handoff opened or closed.",
        HolderLeft = "holder_left" => "The holder's connection ended; the grace period runs.",
        GraceExpired = "grace_expired" => "The grace period ended; the agent owns the tab again.",
        Agent = "agent" => "The agent took the tab back.",
        AgentActivity = "agent_activity" => "The agent's activity on the tab changed.",
    }
    /// What an agent driving the tab over Chrome's debugging protocol does.
    pub enum AgentActivity {
        Active = "active" => "It acted in the last few seconds.",
        Idle = "idle" => "It holds the tab but has not acted recently.",
    }
    /// Why the client asks for an IDR.
    pub enum KeyframeReason {
        DecoderError = "decoder_error" => "The decoder failed.",
        Flush = "flush" => "The renderer flushed.",
        Gap = "gap" => "A frame was missing or unreadable.",
        User = "user" => "The user asked.",
    }
    /// Which JPEG to send.
    pub enum StillKind {
        Still = "still" => "Full viewport.",
        Thumbnail = "thumbnail" => "At most 320 px wide.",
    }
    /// A mouse event's kind.
    pub enum MouseKind {
        Move = "move" => "Pointer moved.",
        Down = "down" => "Button pressed.",
        Up = "up" => "Button released.",
        Wheel = "wheel" => "Wheel or trackpad scroll.",
        Leave = "leave" => "The pointer left the view.",
    }
    /// A mouse button.
    pub enum MouseButton {
        Left = "left" => "Primary.",
        Middle = "middle" => "Middle.",
        Right = "right" => "Secondary.",
    }
    /// A key event's kind.
    pub enum KeyKind {
        RawKeyDown = "rawkeydown" => "Key down, before text is produced.",
        KeyUp = "keyup" => "Key up.",
        Char = "char" => "Text produced by a key press.",
    }
    /// An IME operation.
    pub enum ImeOp {
        SetComposition = "set_composition" => "Replace the marked text.",
        Commit = "commit" => "Commit text.",
        Finish = "finish" => "Finish composing, keeping the marked text.",
        Cancel = "cancel" => "Cancel composing.",
    }
    /// A navigation command.
    pub enum NavOp {
        Navigate = "navigate" => "Load `url`.",
        Back = "back" => "History back.",
        Forward = "forward" => "History forward.",
        Reload = "reload" => "Reload.",
        Stop = "stop" => "Stop loading.",
    }
    /// A control request.
    pub enum ControlOp {
        Take = "take" => "Take control.",
        Release = "release" => "Hand back to the agent.",
    }
    /// Who created a tab.
    #[cfg_attr(feature = "uniffi", derive(uniffi::Enum), uniffi(name = "TabCreator"))]
    pub enum CreatedBy {
        Agent = "agent" => "The agent.",
        User = "user" => "The user.",
    }
    /// Whose viewport is applied (protocol v1.1, design doc section 16.2).
    pub enum ViewportScope {
        Tab = "tab" => "The tab's own (the agent's).",
        Control = "control" => "The holder's, restored when control returns to the agent.",
    }
    /// Mobile emulation (protocol v1.1).
    pub enum MobileEmulation {
        Off = "off" => "A desktop page.",
        Layout = "layout" => "Mobile layout: meta viewport, overlay scroll bars and touch support.",
        Site = "site" => "Mobile layout and a mobile user agent.",
    }
    /// An edit command (protocol v1.1).
    pub enum EditOp {
        Copy = "copy" => "Copy the selection.",
        Cut = "cut" => "Cut the selection.",
        Paste = "paste" => "Insert `text` as a paste.",
        SelectAll = "select_all" => "Select everything in the focused field or page.",
        Undo = "undo" => "Undo.",
        Redo = "redo" => "Redo.",
        Delete = "delete" => "Delete the selection.",
    }
    /// A touch point's phase (protocol v1.1).
    pub enum TouchKind {
        Start = "start" => "The finger went down.",
        Move = "move" => "The finger moved.",
        End = "end" => "The finger lifted.",
        Cancel = "cancel" => "The system cancelled the touch.",
    }
}

/// Protocol v1.1 feature strings (design doc section 16.6).
pub mod features {
    /// `resize.scope` and the restore rules of section 16.2.
    pub const VIEWPORT_SCOPE: &str = "viewport_scope";
    /// `resize.mobile`.
    pub const MOBILE_EMULATION: &str = "mobile_emulation";
    /// `edit` and `clipboard`.
    pub const EDIT: &str = "edit";
    /// `selection` reports (also what a client lists to receive them).
    pub const SELECTION: &str = "selection";
    /// `scroll` reports (also what a client lists to receive them).
    pub const SCROLL_METRICS: &str = "scroll_metrics";
    /// `touch`.
    pub const TOUCH: &str = "touch";
}

/// Largest `edit paste` text, in UTF-8 bytes.
pub const MAX_PASTE_BYTES: usize = 512 * 1024;

/// Modifier and button bits of the `modifiers` field.
pub mod modifiers {
    /// Shift.
    pub const SHIFT: u32 = 1;
    /// Control.
    pub const CTRL: u32 = 1 << 1;
    /// Alt (option).
    pub const ALT: u32 = 1 << 2;
    /// Meta (command).
    pub const META: u32 = 1 << 3;
    /// Caps lock.
    pub const CAPS_LOCK: u32 = 1 << 4;
    /// Num lock.
    pub const NUM_LOCK: u32 = 1 << 5;
    /// Left mouse button down.
    pub const LEFT_BUTTON: u32 = 1 << 6;
    /// Middle mouse button down.
    pub const MIDDLE_BUTTON: u32 = 1 << 7;
    /// Right mouse button down.
    pub const RIGHT_BUTTON: u32 = 1 << 8;
    /// Every defined bit.
    pub const ALL: u32 = (1 << 9) - 1;
}

pub_structs! {
    /// The tab's viewport in CSS px.
    #[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
    #[cfg_attr(feature = "uniffi", derive(uniffi::Record), uniffi(name = "RemoteViewport"))]
    pub struct Viewport {
        #[cfg_attr(feature = "uniffi", uniffi(name = "width"))] pub w: u32 => "Width.",
        #[cfg_attr(feature = "uniffi", uniffi(name = "height"))] pub h: u32 => "Height.",
        pub dpr: f64 => "Device pixel ratio.",
    }
    /// A rectangle in viewport CSS px.
    #[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
    #[cfg_attr(feature = "uniffi", derive(uniffi::Record), uniffi(name = "RemoteRect"))]
    pub struct Rect {
        pub x: f64 => "Left.",
        pub y: f64 => "Top.",
        #[cfg_attr(feature = "uniffi", uniffi(name = "width"))] pub w: f64 => "Width.",
        #[cfg_attr(feature = "uniffi", uniffi(name = "height"))] pub h: f64 => "Height.",
    }
    /// `selection` (v1.1): the page's selection or caret.
    #[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
    #[cfg_attr(feature = "uniffi", derive(uniffi::Record), uniffi(name = "RemoteSelection"))]
    pub struct SelectionState {
        pub editable: bool => "The focus is an editable field.",
        pub collapsed: bool => "Nothing is selected (a caret, or no selection).",
        pub length: u32 => "Selected UTF-16 code units.",
        #[serde(default, skip_serializing_if = "Option::is_none")] pub rect: Option<Rect> => "Where the selection (or the focused field) is, in viewport CSS px.",
    }
    /// `scroll` (v1.1): the main frame's scroll offset and sizes, CSS px.
    #[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
    #[cfg_attr(feature = "uniffi", derive(uniffi::Record), uniffi(name = "RemoteScrollMetrics"))]
    pub struct ScrollMetrics {
        pub x: f64 => "Horizontal offset.",
        pub y: f64 => "Vertical offset.",
        #[cfg_attr(feature = "uniffi", uniffi(name = "content_width"))] pub content_w: f64 => "Content width.",
        #[cfg_attr(feature = "uniffi", uniffi(name = "content_height"))] pub content_h: f64 => "Content height.",
        #[cfg_attr(feature = "uniffi", uniffi(name = "viewport_width"))] pub viewport_w: f64 => "Layout viewport width.",
        #[cfg_attr(feature = "uniffi", uniffi(name = "viewport_height"))] pub viewport_h: f64 => "Layout viewport height.",
    }
    /// A pending agent handoff (`browser_request_human`).
    #[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
    #[cfg_attr(feature = "uniffi", derive(uniffi::Record), uniffi(name = "RemoteBrowserHandoff"))]
    pub struct Handoff {
        pub id: String => "The elicitation id.",
        pub reason: String => "What the agent asks the user to do.",
    }
    /// `nav`: the page's navigation state.
    #[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
    #[cfg_attr(feature = "uniffi", derive(uniffi::Record), uniffi(name = "RemoteBrowserNav"))]
    pub struct NavState {
        pub url: String => "Current URL.",
        pub title: String => "Page title.",
        pub loading: bool => "Loading.",
        pub progress: f64 => "Load progress, 0–1.",
        pub can_go_back: bool => "History back is possible.",
        pub can_go_forward: bool => "History forward is possible.",
        #[serde(default, skip_serializing_if = "Option::is_none")] pub favicon_url: Option<String> => "Favicon.",
    }
    /// `dialog`.
    #[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
    #[cfg_attr(feature = "uniffi", derive(uniffi::Record), uniffi(name = "RemoteBrowserDialog"))]
    pub struct DialogOpened {
        pub id: String => "Id for `dialog_reply`.",
        pub kind: DialogKind => "Kind.",
        pub message: String => "The page's message.",
        #[serde(default, skip_serializing_if = "Option::is_none")] pub default_text: Option<String> => "`prompt()`'s default text.",
        #[serde(default, skip_serializing_if = "Option::is_none")] pub origin: Option<String> => "The page origin.",
    }
    /// `stats`.
    #[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
    #[cfg_attr(feature = "uniffi", derive(uniffi::Record), uniffi(name = "RemoteBrowserStats"))]
    pub struct Stats {
        pub fps: f64 => "Frames per second sent.",
        pub kbps: f64 => "Kilobits per second sent.",
        pub encode_ms_p50: f64 => "Median encode time.",
        pub encode_ms_p95: f64 => "95th percentile encode time.",
        pub in_flight_frames: u32 => "Unacked frames.",
        pub in_flight_bytes: u64 => "Unacked bytes.",
        pub host_cpu: f64 => "Host CPU in cores.",
    }
    /// A UTF-16 range.
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
    #[cfg_attr(feature = "uniffi", derive(uniffi::Record), uniffi(name = "ImeRange"))]
    pub struct TextRange {
        pub start: u32 => "Start offset.",
        pub end: u32 => "End offset.",
    }
}

eq_structs! {
    /// `edit` (v1.1).
    pub struct EditCommand {
        req op: EditOp => "The command.",
        opt text: String => "The text to paste.",
    }
    /// `clipboard` (v1.1): the text a `copy` or `cut` took from the page.
    pub struct ClipboardText {
        req op: EditOp => "`copy` or `cut`.",
        req text: String => "The text.",
    }
    /// Control ownership as one connection sees it.
    pub struct ControlState {
        req owner: Owner => "Who owns the tab.",
        opt holder: Holder => "Which connection holds the user's control.",
        opt user_id: String => "The controlling user.",
        opt handoff: Handoff => "A pending handoff.",
        opt agent: AgentActivity => "The agent's activity while its proxy holds the tab.",
    }
    /// The ack window.
    #[derive(Copy)]
    pub struct AckWindow {
        req max_frames: u32 => "Unacked frames allowed.",
        req max_bytes: u64 => "Unacked bytes allowed.",
    }
    /// `control`.
    pub struct ControlUpdate {
        /// The new state.
        #[serde(flatten)]
        state: ControlState,
        opt reason: ControlReason => "Why it changed.",
    }
    /// `error`.
    pub struct HostError {
        req code: String => "Machine-readable code, for example `not_in_control`.",
        req message: String => "Detail.",
        req fatal: bool => "A close follows.",
    }
    /// The client's `hello`.
    pub struct ClientHello {
        req protocol: u32 => "Protocol major.",
        req client: String => "Client name and platform.",
        req decoders: Vec<String> => "Codecs the client decodes.",
        req mode: AttachMode => "Requested mode.",
        req visible: bool => "Whether the client shows video now.",
        /// Optional capabilities.
        #[serde(default)]
        features: Vec<String>,
    }
    /// `key`.
    pub struct KeyEvent {
        req kind: KeyKind => "Kind.",
        req code: String => "DOM `KeyboardEvent.code`.",
        req key: String => "DOM `KeyboardEvent.key`.",
        opt text: String => "Characters to insert, for `char`.",
        req modifiers: u32 => "[`modifiers`] bits.",
        req repeat: bool => "Auto-repeat.",
    }
    /// `ime`.
    pub struct ImeEvent {
        req op: ImeOp => "Operation.",
        opt text: String => "Marked or committed text.",
        opt selection: TextRange => "Selection within `text`.",
        opt replacement: TextRange => "Range of the field to replace.",
    }
    /// `nav` from the client.
    pub struct NavCommand {
        req op: NavOp => "Operation.",
        opt url: String => "URL, for `navigate`.",
    }
    /// `dialog_reply`.
    pub struct DialogReply {
        req id: String => "The dialog.",
        req accept: bool => "OK or Cancel.",
        opt text: String => "Text for `prompt()`.",
    }
}

wire_structs! {
    /// `viewport` from the host: the viewport and, in v1.1, whose it is.
    #[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
    pub struct ViewportUpdate {
        /// The viewport.
        #[serde(flatten)]
        viewport: Viewport,
        opt scope: ViewportScope => "Whose viewport it is; absent means `tab`.",
        opt mobile: MobileEmulation => "Mobile emulation; absent means `off`.",
        opt agent: Viewport => "The agent's viewport while `scope` is `control`.",
    }
    /// `resize` from the client.
    #[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
    pub struct ResizeRequest {
        /// The viewport wanted.
        #[serde(flatten)]
        viewport: Viewport,
        opt scope: ViewportScope => "Whose viewport this is; absent means `tab`.",
        opt mobile: MobileEmulation => "Mobile emulation; non-`off` forces `scope: control`.",
    }
    /// `touch` (v1.1): one touch point.
    #[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
    pub struct TouchEvent {
        req kind: TouchKind => "Phase.",
        req id: u32 => "Stable per finger.",
        req x: f64 => "X in CSS px.",
        req y: f64 => "Y in CSS px.",
        opt radius: f64 => "Contact radius in CSS px.",
        opt pressure: f64 => "Pressure, 0–1.",
        req modifiers: u32 => "[`modifiers`] bits.",
    }
    /// Effective stream settings.
    #[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
    pub struct Settings {
        req max_fps: u32 => "Frame-rate cap.",
        req quality: Quality => "Quality preset.",
        req scale: f64 => "Encode scale, 0.25–1.",
        req codec: CodecPreference => "Codec preference.",
    }
    /// The host's `hello`.
    #[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
    pub struct HostHello {
        req protocol: u32 => "Protocol major in use.",
        req tab_id: String => "The tab.",
        req profile: String => "The tab's profile.",
        req host_version: String => "Host build version.",
        req mode: AttachMode => "The authoritative mode.",
        /// Codecs the host can send.
        #[serde(default)]
        codecs: Vec<String>,
        req viewport: Viewport => "The viewport.",
        req control: ControlState => "Control state.",
        req settings: Settings => "Effective settings.",
        req window: AckWindow => "The ack window.",
        /// Optional capabilities.
        #[serde(default)]
        features: Vec<String>,
    }
    /// A custom cursor image.
    #[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
    pub struct CustomCursor {
        req png_base64: String => "PNG, base64.",
        req hotspot_x: f64 => "Hotspot x in image px.",
        req hotspot_y: f64 => "Hotspot y in image px.",
        req scale: f64 => "Image scale (device px per CSS px).",
    }
    /// `cursor`.
    #[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
    pub struct CursorUpdate {
        req cursor: String => "A CSS `cursor` keyword, or `custom`.",
        opt custom: CustomCursor => "The image for `custom`.",
    }
    /// `text_input`.
    #[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
    pub struct TextInputUpdate {
        req mode: TextInputMode => "Virtual keyboard mode.",
        opt caret_rect: Rect => "Caret position.",
    }
    /// `mouse`.
    #[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
    pub struct MouseEvent {
        req kind: MouseKind => "Kind.",
        req x: f64 => "X in CSS px.",
        req y: f64 => "Y in CSS px.",
        opt button: MouseButton => "Button, for `down` and `up`.",
        opt clicks: u8 => "Click count, for `down` and `up`.",
        req modifiers: u32 => "[`modifiers`] bits.",
        opt dx: f64 => "Wheel x delta, CSS px.",
        opt dy: f64 => "Wheel y delta, CSS px; positive scrolls content down.",
    }
    /// `settings` from the client: only the fields to change.
    #[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
    pub struct SettingsUpdate {
        opt max_fps: u32 => "Frame-rate cap.",
        opt quality: Quality => "Quality preset.",
        opt scale: f64 => "Encode scale.",
        opt codec: CodecPreference => "Codec preference.",
        opt stats: bool => "Per-connection stats.",
    }
}

pub_enums! {
    /// Why a text frame could not be decoded.
    #[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
    pub enum MessageError {
        #[error("message is not JSON: {message}")] Syntax { message: String => "The parser's message." } => "Not JSON.",
        #[error("message is not an object with a string type")] NoType => "Not an object with a string `type`.",
        #[error("message {message_type:?} is malformed: {message}")] Invalid {
            message_type: String => "Its `type`.",
            message: String => "The decoder's message.",
        } => "A known type with the wrong shape.",
        #[error("message could not be encoded: {message}")] Encode { message: String => "The serializer's message." } => "Encoding failed (a non-finite number).",
    }
}

fn split(text: &str) -> Result<(String, Map<String, Value>), MessageError> {
    let value: Value = serde_json::from_str(text).map_err(|error| MessageError::Syntax {
        message: error.to_string(),
    })?;
    let Value::Object(map) = value else {
        return Err(MessageError::NoType);
    };
    let message_type = map
        .get("type")
        .and_then(Value::as_str)
        .ok_or(MessageError::NoType)?
        .to_owned();
    Ok((message_type, map))
}

fn body<T: DeserializeOwned>(
    message_type: &str,
    map: &Map<String, Value>,
) -> Result<T, MessageError> {
    serde_json::from_value(Value::Object(map.clone())).map_err(|error| MessageError::Invalid {
        message_type: message_type.to_owned(),
        message: error.to_string(),
    })
}

fn field<T: DeserializeOwned>(
    message_type: &str,
    map: &Map<String, Value>,
    name: &str,
) -> Result<T, MessageError> {
    let value = map.get(name).cloned().unwrap_or(Value::Null);
    serde_json::from_value(value).map_err(|error| MessageError::Invalid {
        message_type: message_type.to_owned(),
        message: format!("field {name}: {error}"),
    })
}

fn encode_with_type(message_type: &str, body: Value) -> Result<String, MessageError> {
    let mut map = match body {
        Value::Object(map) => map,
        Value::Null => Map::new(),
        other => {
            return Err(MessageError::Encode {
                message: format!("{message_type} body is not an object: {other}"),
            });
        }
    };
    map.insert("type".to_owned(), Value::String(message_type.to_owned()));
    Ok(Value::Object(map).to_string())
}

fn to_value(value: &impl Serialize) -> Result<Value, MessageError> {
    serde_json::to_value(value).map_err(|error| MessageError::Encode {
        message: error.to_string(),
    })
}

fn object(pairs: &[(&str, Value)]) -> Value {
    Value::Object(
        pairs
            .iter()
            .map(|(name, value)| ((*name).to_owned(), value.clone()))
            .collect(),
    )
}

macro_rules! remote_messages {
    ( @enum $(#[$meta:meta])* pub enum $name:ident { $($acc:tt)* } ) => {
        $(#[$meta])*
        #[derive(Debug, Clone, PartialEq)]
        pub enum $name {
            $($acc)*
            /// A type this side does not know.
            Unknown {
                /// Its `type`.
                message_type: String,
                /// The message.
                raw: Map<String, Value>,
            },
        }
    };
    (
        @enum $(#[$meta:meta])* pub enum $name:ident { $($acc:tt)* }
        $var:ident($ty:ty) = $wire:literal => $doc:literal, $($rest:tt)*
    ) => {
        remote_messages! { @enum $(#[$meta])* pub enum $name { $($acc)* #[doc = $doc] $var($ty), } $($rest)* }
    };
    (
        @enum $(#[$meta:meta])* pub enum $name:ident { $($acc:tt)* }
        $var:ident { $f:ident : $ty:ty => $fdoc:literal } = $wire:literal => $doc:literal, $($rest:tt)*
    ) => {
        remote_messages! { @enum $(#[$meta])* pub enum $name { $($acc)* #[doc = $doc] $var { #[doc = $fdoc] $f: $ty, }, } $($rest)* }
    };
    ( @decode $mt:ident $map:ident [ $($arms:tt)* ] ) => {
        match $mt.as_str() {
            $($arms)*
            _ => Self::Unknown { message_type: $mt, raw: $map },
        }
    };
    (
        @decode $mt:ident $map:ident [ $($arms:tt)* ]
        $var:ident($ty:ty) = $wire:literal => $doc:literal, $($rest:tt)*
    ) => {
        remote_messages! { @decode $mt $map [ $($arms)* $wire => Self::$var(body($mt.as_str(), &$map)?), ] $($rest)* }
    };
    (
        @decode $mt:ident $map:ident [ $($arms:tt)* ]
        $var:ident { $f:ident : $ty:ty => $fdoc:literal } = $wire:literal => $doc:literal, $($rest:tt)*
    ) => {
        remote_messages! { @decode $mt $map [ $($arms)* $wire => Self::$var { $f: field($mt.as_str(), &$map, stringify!($f))? }, ] $($rest)* }
    };
    ( @encode $self:ident [ $($arms:tt)* ] ) => {
        match $self {
            $($arms)*
            Self::Unknown { message_type, raw } => encode_with_type(message_type, Value::Object(raw.clone())),
        }
    };
    (
        @encode $self:ident [ $($arms:tt)* ]
        $var:ident($ty:ty) = $wire:literal => $doc:literal, $($rest:tt)*
    ) => {
        remote_messages! { @encode $self [ $($arms)* Self::$var(v) => encode_with_type($wire, to_value(v)?), ] $($rest)* }
    };
    (
        @encode $self:ident [ $($arms:tt)* ]
        $var:ident { $f:ident : $ty:ty => $fdoc:literal } = $wire:literal => $doc:literal, $($rest:tt)*
    ) => {
        remote_messages! { @encode $self [ $($arms)* Self::$var { $f } => encode_with_type($wire, object(&[(stringify!($f), to_value($f)?)])), ] $($rest)* }
    };
    ( $(#[$meta:meta])* pub enum $name:ident { $($body:tt)* } ) => {
        remote_messages! { @enum $(#[$meta])* pub enum $name {} $($body)* }
        impl $name {
            /// Decodes one text frame.
            /// # Errors
            /// [`MessageError`] for non-JSON, a missing `type`, or a known type with the wrong shape.
            pub fn decode(text: &str) -> Result<Self, MessageError> {
                let (message_type, map) = split(text)?;
                Ok(remote_messages! { @decode message_type map [] $($body)* })
            }

            /// The text frame for this message.
            /// # Errors
            /// [`MessageError::Encode`] for a non-finite number.
            pub fn encode(&self) -> Result<String, MessageError> {
                remote_messages! { @encode self [] $($body)* }
            }
        }
    };
}

remote_messages! {
    /// A message from the host.
    pub enum HostMessage {
        Hello(Box<HostHello>) = "hello" => "`hello`.",
        Nav(NavState) = "nav" => "`nav`.",
        Cursor(CursorUpdate) = "cursor" => "`cursor`.",
        TextInput(TextInputUpdate) = "text_input" => "`text_input`.",
        Control(ControlUpdate) = "control" => "`control`.",
        Dialog(DialogOpened) = "dialog" => "`dialog`.",
        DialogClosed { id: String => "The dialog." } = "dialog_closed" => "`dialog_closed`.",
        Viewport(ViewportUpdate) = "viewport" => "`viewport`.",
        Settings(Settings) = "settings" => "`settings`.",
        Clipboard(ClipboardText) = "clipboard" => "`clipboard` (v1.1).",
        Selection(SelectionState) = "selection" => "`selection` (v1.1).",
        Scroll(ScrollMetrics) = "scroll" => "`scroll` (v1.1).",
        Stats(Stats) = "stats" => "`stats`.",
        Pong { nonce: String => "The ping's nonce." } = "pong" => "`pong`.",
        Error(HostError) = "error" => "`error`.",
        TabClosed { reason: TabClosedReason => "Why." } = "tab_closed" => "`tab_closed`.",
    }
}

remote_messages! {
    /// A message from the client.
    pub enum ClientMessage {
        Hello(ClientHello) = "hello" => "`hello`.",
        Ack { seq: u32 => "Highest received `seq`." } = "ack" => "`ack`.",
        KeyframeRequest { reason: KeyframeReason => "Why." } = "keyframe_request" => "`keyframe_request`.",
        Visibility { visible: bool => "Shown." } = "visibility" => "`visibility`.",
        StillRequest { kind: StillKind => "Which JPEG." } = "still_request" => "`still_request`.",
        Mouse(MouseEvent) = "mouse" => "`mouse`.",
        Key(KeyEvent) = "key" => "`key`.",
        Ime(ImeEvent) = "ime" => "`ime`.",
        Nav(NavCommand) = "nav" => "`nav`.",
        Resize(ResizeRequest) = "resize" => "`resize`.",
        Edit(EditCommand) = "edit" => "`edit` (v1.1).",
        Touch(TouchEvent) = "touch" => "`touch` (v1.1).",
        Control { op: ControlOp => "Take or release." } = "control" => "`control`.",
        DialogReply(DialogReply) = "dialog_reply" => "`dialog_reply`.",
        Settings(SettingsUpdate) = "settings" => "`settings`.",
        Ping { nonce: String => "Echoed in `pong`." } = "ping" => "`ping`.",
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    struct Refusing;

    impl Serialize for Refusing {
        fn serialize<S: serde::Serializer>(&self, _s: S) -> Result<S::Ok, S::Error> {
            Err(serde::ser::Error::custom("refused"))
        }
    }

    #[test]
    fn encode_with_type_and_to_value_errors() {
        assert_eq!(
            encode_with_type("ping", Value::Null).unwrap(),
            r#"{"type":"ping"}"#
        );
        assert!(matches!(
            encode_with_type("ping", Value::Bool(true)),
            Err(MessageError::Encode { message }) if message.contains("not an object")
        ));
        assert!(matches!(
            to_value(&Refusing),
            Err(MessageError::Encode { message }) if message.contains("refused")
        ));
    }
}
