//! Remote agent browser protocol v1 (with the v1.1 features of section 16): the binary media header and JSON control messages.

pub mod header;
pub mod messages;

#[cfg(test)]
mod fixture_tests;
pub use header::{
    HEADER_LEN, HEADER_VERSION, HeaderError, MAGIC, MAX_FRAME_BYTES, MediaFrame, MediaHeader,
    MediaKind, decode_frame,
};
pub use messages::{
    AckWindow, AgentActivity, AttachMode, ClientHello, ClientMessage, ClipboardText,
    CodecPreference, ControlOp, ControlReason, ControlState, ControlUpdate, CreatedBy,
    CursorUpdate, CustomCursor, DialogKind, DialogOpened, DialogReply, EditCommand, EditOp,
    Handoff, Holder, HostError, HostHello, HostMessage, ImeEvent, ImeOp, KeyEvent, KeyKind,
    KeyframeReason, MAX_PASTE_BYTES, MessageError, MobileEmulation, MouseButton, MouseEvent,
    MouseKind, NavCommand, NavOp, NavState, Owner, PROTOCOL_VERSION, Quality, Rect, ResizeRequest,
    ScrollMetrics, SelectionState, Settings, SettingsUpdate, Stats, StillKind, TabClosedReason,
    TextInputMode, TextInputUpdate, TextRange, TouchEvent, TouchKind, Viewport, ViewportScope,
    ViewportUpdate, features, modifiers,
};
