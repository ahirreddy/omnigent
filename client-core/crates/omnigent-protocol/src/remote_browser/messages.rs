//! JSON control messages for the remote browser protocol.

use serde::de::DeserializeOwned;
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};

use crate::wire_enum::{closed_wire_enum, eq_structs, pub_structs, wire_enum, wire_structs};

pub const PROTOCOL_VERSION: u32 = 1;
pub const MAX_PASTE_BYTES: usize = 512 * 1024;

wire_enum! {
    #[cfg_attr(feature = "uniffi", derive(uniffi::Enum), uniffi(name = "RemoteBrowserMode"))]
    pub enum AttachMode { View = "view", Control = "control" }
    #[cfg_attr(feature = "uniffi", derive(uniffi::Enum), uniffi(name = "ControlOwner"))]
    pub enum Owner { Agent = "agent", User = "user" }
    pub enum Holder { This = "this", Other = "other" }
    #[cfg_attr(feature = "uniffi", derive(uniffi::Enum), uniffi(name = "StreamQuality"))]
    pub enum Quality { Low = "low", Medium = "medium", High = "high" }
    #[cfg_attr(feature = "uniffi", derive(uniffi::Enum), uniffi(name = "StreamCodec"))]
    pub enum CodecPreference { Auto = "auto", H264 = "h264", Jpeg = "jpeg" }
    #[cfg_attr(feature = "uniffi", derive(uniffi::Enum), uniffi(name = "TextInputKind"))]
    pub enum TextInputMode {
        None = "none", Text = "text", Tel = "tel", Url = "url", Email = "email",
        Numeric = "numeric", Decimal = "decimal", Search = "search",
    }
    #[cfg_attr(feature = "uniffi", derive(uniffi::Enum), uniffi(name = "RemoteDialogKind"))]
    pub enum DialogKind {
        Alert = "alert", Confirm = "confirm", Prompt = "prompt",
        BeforeUnload = "beforeunload", FileChooser = "file_chooser",
    }
    #[cfg_attr(feature = "uniffi", derive(uniffi::Enum), uniffi(name = "RemoteTabClosedReason"))]
    pub enum TabClosedReason { Closed = "closed", Crashed = "crashed", HostExit = "host_exit" }
    pub enum ControlReason {
        Take = "take", Release = "release", Handoff = "handoff", HolderLeft = "holder_left",
        GraceExpired = "grace_expired", Agent = "agent", AgentActivity = "agent_activity",
    }
    #[cfg_attr(feature = "uniffi", derive(uniffi::Enum), uniffi(name = "RemoteBrowserAgentActivity"))]
    pub enum AgentActivity { Active = "active", Idle = "idle" }
    pub enum ControlOp { Take = "take", Release = "release" }
    #[cfg_attr(feature = "uniffi", derive(uniffi::Enum), uniffi(name = "TabCreator"))]
    pub enum CreatedBy { Agent = "agent", User = "user" }
    #[cfg_attr(feature = "uniffi", derive(uniffi::Enum), uniffi(name = "RemoteViewportScope"))]
    pub enum ViewportScope { Tab = "tab", Control = "control" }
    #[cfg_attr(feature = "uniffi", derive(uniffi::Enum), uniffi(name = "RemoteMobileEmulation"))]
    pub enum MobileEmulation { Off = "off", Layout = "layout", Site = "site" }
    #[cfg_attr(feature = "uniffi", derive(uniffi::Enum), uniffi(name = "RemoteEditOp"))]
    pub enum EditOp {
        Copy = "copy", Cut = "cut", Paste = "paste", SelectAll = "select_all",
        Undo = "undo", Redo = "redo", Delete = "delete",
    }
}

closed_wire_enum! {
    #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
    pub enum KeyframeReason { DecoderError = "decoder_error", Flush = "flush", Gap = "gap", User = "user" }
    #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
    pub enum StillKind { Still = "still", Thumbnail = "thumbnail" }
    #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
    pub enum MouseKind { Move = "move", Down = "down", Up = "up", Wheel = "wheel", Leave = "leave" }
    #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
    pub enum MouseButton { Left = "left", Middle = "middle", Right = "right" }
    #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
    pub enum KeyKind { RawKeyDown = "rawkeydown", KeyUp = "keyup", Char = "char" }
    #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
    pub enum ImeOp { SetComposition = "set_composition", Commit = "commit", Finish = "finish", Cancel = "cancel" }
    #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
    pub enum NavOp { Navigate = "navigate", Back = "back", Forward = "forward", Reload = "reload", Stop = "stop" }
    #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
    pub enum TouchKind { Start = "start", Move = "move", End = "end", Cancel = "cancel" }
}

pub mod features {
    pub const VIEWPORT_SCOPE: &str = "viewport_scope";
    pub const MOBILE_EMULATION: &str = "mobile_emulation";
    pub const EDIT: &str = "edit";
    pub const SELECTION: &str = "selection";
    pub const SCROLL_METRICS: &str = "scroll_metrics";
    pub const TOUCH: &str = "touch";
}

pub mod modifiers {
    pub const SHIFT: u32 = 1;
    pub const CTRL: u32 = 1 << 1;
    pub const ALT: u32 = 1 << 2;
    pub const META: u32 = 1 << 3;
    pub const CAPS_LOCK: u32 = 1 << 4;
    pub const NUM_LOCK: u32 = 1 << 5;
    pub const LEFT_BUTTON: u32 = 1 << 6;
    pub const MIDDLE_BUTTON: u32 = 1 << 7;
    pub const RIGHT_BUTTON: u32 = 1 << 8;
    pub const ALL: u32 = (1 << 9) - 1;
}

macro_rules! uniffi_wire_structs {
    ($( [$($d:path),+] $uniffi:literal pub struct $name:ident { $($body:tt)* } )+) => {
        pub_structs! {
            $(
                #[derive(Debug, Clone, $($d,)+ Serialize, Deserialize)]
                #[cfg_attr(feature = "uniffi", derive(uniffi::Record), uniffi(name = $uniffi))]
                pub struct $name { $($body)* }
            )+
        }
    };
}

uniffi_wire_structs! {
    [Copy, PartialEq] "RemoteViewport" pub struct Viewport {
        #[cfg_attr(feature = "uniffi", uniffi(name = "width"))] w: u32,
        #[cfg_attr(feature = "uniffi", uniffi(name = "height"))] h: u32,
        dpr: f64,
    }
    [Copy, PartialEq] "RemoteRect" pub struct Rect {
        x: f64, y: f64,
        #[cfg_attr(feature = "uniffi", uniffi(name = "width"))] w: f64,
        #[cfg_attr(feature = "uniffi", uniffi(name = "height"))] h: f64,
    }
    [Copy, PartialEq] "RemoteSelection" pub struct SelectionState {
        editable: bool, collapsed: bool, length: u32,
        #[serde(default, skip_serializing_if = "Option::is_none")] rect: Option<Rect>,
    }
    [Copy, PartialEq] "RemoteScrollMetrics" pub struct ScrollMetrics {
        x: f64, y: f64,
        #[cfg_attr(feature = "uniffi", uniffi(name = "content_width"))] content_w: f64,
        #[cfg_attr(feature = "uniffi", uniffi(name = "content_height"))] content_h: f64,
        #[cfg_attr(feature = "uniffi", uniffi(name = "viewport_width"))] viewport_w: f64,
        #[cfg_attr(feature = "uniffi", uniffi(name = "viewport_height"))] viewport_h: f64,
    }
    [PartialEq, Eq, Hash] "RemoteBrowserHandoff" pub struct Handoff { id: String, reason: String }
    [PartialEq] "RemoteBrowserNav" pub struct NavState {
        url: String, title: String, loading: bool, progress: f64,
        can_go_back: bool, can_go_forward: bool,
        #[serde(default, skip_serializing_if = "Option::is_none")] favicon_url: Option<String>,
    }
    [PartialEq, Eq, Hash] "RemoteBrowserDialog" pub struct DialogOpened {
        id: String, kind: DialogKind, message: String,
        #[serde(default, skip_serializing_if = "Option::is_none")] default_text: Option<String>,
        #[serde(default, skip_serializing_if = "Option::is_none")] origin: Option<String>,
    }
    [PartialEq] "RemoteBrowserStats" pub struct Stats {
        fps: f64, kbps: f64, encode_ms_p50: f64, encode_ms_p95: f64,
        in_flight_frames: u32, in_flight_bytes: u64, host_cpu: f64,
    }
    [Copy, PartialEq, Eq, Hash] "ImeRange" pub struct TextRange { start: u32, end: u32 }
    [PartialEq] "RemoteBrowserTextInput" pub struct TextInputUpdate {
        mode: TextInputMode,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        #[cfg_attr(feature = "uniffi", uniffi(name = "caret"))]
        caret_rect: Option<Rect>,
    }
}

eq_structs! {
    pub struct EditCommand { req op: EditOp, opt text: String }
    pub struct ClipboardText { req { op: EditOp, text: String } }
    pub struct ControlState {
        req owner: Owner,
        opt { holder: Holder, user_id: String, handoff: Handoff, agent: AgentActivity },
    }
    #[derive(Copy)]
    pub struct AckWindow { req { max_frames: u32, max_bytes: u64 } }
    pub struct ControlUpdate { #[serde(flatten)] state: ControlState, opt reason: ControlReason }
    pub struct HostError { req { code: String, message: String, fatal: bool } }
    pub struct ClientHello {
        req { protocol: u32, client: String, decoders: Vec<String>, mode: AttachMode, visible: bool },
        #[serde(default)] features: Vec<String>,
    }
    pub struct KeyEvent {
        req { kind: KeyKind, code: String, key: String },
        opt text: String, req { modifiers: u32, repeat: bool },
    }
    #[cfg_attr(feature = "uniffi", derive(uniffi::Record), uniffi(name = "ImeInput"))]
    pub struct ImeEvent {
        req op: ImeOp, opt { text: String, selection: TextRange, replacement: TextRange },
    }
    pub struct NavCommand { req op: NavOp, opt url: String }
    pub struct DialogReply { req { id: String, accept: bool }, opt text: String }
}

wire_structs! {
    pub struct ViewportUpdate {
        #[serde(flatten)] viewport: Viewport,
        opt { scope: ViewportScope, mobile: MobileEmulation, agent: Viewport },
    }
    pub struct ResizeRequest {
        #[serde(flatten)] viewport: Viewport,
        opt { scope: ViewportScope, mobile: MobileEmulation },
    }
    #[cfg_attr(feature = "uniffi", derive(uniffi::Record), uniffi(name = "TouchInput"))]
    pub struct TouchEvent {
        req { kind: TouchKind, id: u32, x: f64, y: f64 },
        opt { radius: f64, pressure: f64 },
        req modifiers: u32,
    }
    #[cfg_attr(feature = "uniffi", derive(uniffi::Record), uniffi(name = "RemoteBrowserSettings"))]
    pub struct Settings { req { max_fps: u32, quality: Quality, scale: f64, codec: CodecPreference } }
    pub struct HostHello {
        req { protocol: u32, tab_id: String, profile: String, host_version: String, mode: AttachMode },
        #[serde(default)] codecs: Vec<String>,
        req { viewport: Viewport, control: ControlState, settings: Settings, window: AckWindow },
        #[serde(default)] features: Vec<String>,
    }
    pub struct CustomCursor { req { png_base64: String, hotspot_x: f64, hotspot_y: f64, scale: f64 } }
    pub struct CursorUpdate { req cursor: String, opt custom: CustomCursor }
    pub struct MouseEvent {
        req { kind: MouseKind, x: f64, y: f64 },
        opt { button: MouseButton, clicks: u8 },
        req modifiers: u32,
        opt { dx: f64, dy: f64 },
    }
    #[derive(Default)]
    #[cfg_attr(feature = "uniffi", derive(uniffi::Record), uniffi(name = "RemoteBrowserSettingsUpdate"))]
    pub struct SettingsUpdate { opt { max_fps: u32, quality: Quality, scale: f64, codec: CodecPreference, stats: bool } }
}

#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum MessageError {
    #[error("message is not JSON: {message}")]
    Syntax { message: String },
    #[error("message is not an object with a string type")]
    NoType,
    #[error("message {message_type:?} is malformed: {message}")]
    Invalid {
        message_type: String,
        message: String,
    },
    #[error("message could not be encoded: {message}")]
    Encode { message: String },
}

fn split(text: &str) -> Result<(String, Map<String, Value>), MessageError> {
    let Value::Object(map) =
        serde_json::from_str::<Value>(text).map_err(|e| MessageError::Syntax {
            message: e.to_string(),
        })?
    else {
        return Err(MessageError::NoType);
    };
    let mt = map
        .get("type")
        .and_then(Value::as_str)
        .ok_or(MessageError::NoType)?
        .to_owned();
    Ok((mt, map))
}
fn body<T: DeserializeOwned>(mt: &str, map: &Map<String, Value>) -> Result<T, MessageError> {
    serde_json::from_value(Value::Object(map.clone())).map_err(|e| MessageError::Invalid {
        message_type: mt.to_owned(),
        message: e.to_string(),
    })
}
fn field<T: DeserializeOwned>(
    mt: &str,
    map: &Map<String, Value>,
    name: &str,
) -> Result<T, MessageError> {
    serde_json::from_value(map.get(name).cloned().unwrap_or(Value::Null)).map_err(|e| {
        MessageError::Invalid {
            message_type: mt.to_owned(),
            message: format!("field {name}: {e}"),
        }
    })
}
fn encode_with_type(mt: &str, body: Value) -> Result<String, MessageError> {
    let mut map = match body {
        Value::Object(map) => map,
        Value::Null => Map::new(),
        other => {
            return Err(MessageError::Encode {
                message: format!("{mt} body is not an object: {other}"),
            });
        }
    };
    map.insert("type".to_owned(), Value::String(mt.to_owned()));
    Ok(Value::Object(map).to_string())
}
fn to_value(value: &impl Serialize) -> Result<Value, MessageError> {
    serde_json::to_value(value).map_err(|e| MessageError::Encode {
        message: e.to_string(),
    })
}

macro_rules! remote_messages {
    (@enum $n:ident { $($acc:tt)* }) => {
        #[derive(Debug, Clone, PartialEq)]
        pub enum $n { $($acc)* Unknown { message_type: String, raw: Map<String, Value> } }
    };
    (@enum $n:ident { $($acc:tt)* } $v:ident($t:ty) = $w:literal, $($r:tt)*) => {
        remote_messages! { @enum $n { $($acc)* $v($t), } $($r)* }
    };
    (@enum $n:ident { $($acc:tt)* } $v:ident { $f:ident : $t:ty } = $w:literal, $($r:tt)*) => {
        remote_messages! { @enum $n { $($acc)* $v { $f: $t }, } $($r)* }
    };
    (@dec $mt:ident $map:ident [ $($arms:tt)* ]) => {
        match $mt.as_str() { $($arms)* _ => Self::Unknown { message_type: $mt, raw: $map } }
    };
    (@dec $mt:ident $map:ident [ $($arms:tt)* ] $v:ident($t:ty) = $w:literal, $($r:tt)*) => {
        remote_messages! { @dec $mt $map [ $($arms)* $w => Self::$v(body(&$mt, &$map)?), ] $($r)* }
    };
    (@dec $mt:ident $map:ident [ $($arms:tt)* ] $v:ident { $f:ident : $t:ty } = $w:literal, $($r:tt)*) => {
        remote_messages! { @dec $mt $map [ $($arms)* $w => Self::$v { $f: field(&$mt, &$map, stringify!($f))? }, ] $($r)* }
    };
    (@enc $self:ident [ $($arms:tt)* ]) => {
        match $self {
            $($arms)*
            Self::Unknown { message_type, raw } => encode_with_type(message_type, Value::Object(raw.clone())),
        }
    };
    (@enc $self:ident [ $($arms:tt)* ] $v:ident($t:ty) = $w:literal, $($r:tt)*) => {
        remote_messages! { @enc $self [ $($arms)* Self::$v(v) => encode_with_type($w, to_value(v)?), ] $($r)* }
    };
    (@enc $self:ident [ $($arms:tt)* ] $v:ident { $f:ident : $t:ty } = $w:literal, $($r:tt)*) => {
        remote_messages! { @enc $self [ $($arms)* Self::$v { $f } => encode_with_type($w, Value::Object(Map::from_iter([(stringify!($f).to_owned(), to_value($f)?)]))), ] $($r)* }
    };
    ($( pub enum $n:ident { $($body:tt)* } )+) => {
        $(
            remote_messages! { @enum $n {} $($body)* }
            impl $n {
                pub fn decode(text: &str) -> Result<Self, MessageError> {
                    let (mt, map) = split(text)?;
                    Ok(remote_messages! { @dec mt map [] $($body)* })
                }
                pub fn encode(&self) -> Result<String, MessageError> {
                    remote_messages! { @enc self [] $($body)* }
                }
            }
        )+
    };
}

remote_messages! {
    pub enum HostMessage {
        Hello(Box<HostHello>) = "hello", Nav(NavState) = "nav", Cursor(CursorUpdate) = "cursor",
        TextInput(TextInputUpdate) = "text_input", Control(ControlUpdate) = "control",
        Dialog(DialogOpened) = "dialog", DialogClosed { id: String } = "dialog_closed",
        Viewport(ViewportUpdate) = "viewport", Settings(Settings) = "settings",
        Clipboard(ClipboardText) = "clipboard", Selection(SelectionState) = "selection",
        Scroll(ScrollMetrics) = "scroll", Stats(Stats) = "stats",
        Pong { nonce: String } = "pong", Error(HostError) = "error",
        TabClosed { reason: TabClosedReason } = "tab_closed",
    }
    pub enum ClientMessage {
        Hello(ClientHello) = "hello", Ack { seq: u32 } = "ack",
        KeyframeRequest { reason: KeyframeReason } = "keyframe_request",
        Visibility { visible: bool } = "visibility", StillRequest { kind: StillKind } = "still_request",
        Mouse(MouseEvent) = "mouse", Key(KeyEvent) = "key", Ime(ImeEvent) = "ime",
        Nav(NavCommand) = "nav", Resize(ResizeRequest) = "resize", Edit(EditCommand) = "edit",
        Touch(TouchEvent) = "touch", Control { op: ControlOp } = "control",
        DialogReply(DialogReply) = "dialog_reply", Settings(SettingsUpdate) = "settings",
        Ping { nonce: String } = "ping",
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
        crate::test_support::chk! {
            encode_with_type("ping", Value::Bool(true)) => Err(MessageError::Encode { message }) if message.contains("not an object");
            to_value(&Refusing) => Err(MessageError::Encode { message }) if message.contains("refused");
        }
    }
}
