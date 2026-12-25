//! Remote agent browser: the client side of protocol v1 (design doc section 5).

pub mod attach;
pub mod codec;
pub mod input;
pub mod keymap;
pub mod rest;
pub mod state;
pub mod viewport;

/// Which protocol to use when opening a remote browser.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
#[cfg_attr(
    feature = "uniffi",
    derive(uniffi::Enum),
    uniffi(name = "RemoteBrowserBackend")
)]
pub enum BrowserBackend {
    /// A session's headless Chrome with a live JPEG stream.
    Chrome,
    /// An individually allocated tab with the remote browser v1 protocol.
    HostedTab,
}

#[cfg(test)]
#[allow(clippy::redundant_pub_crate, reason = "shared by sibling test modules")]
mod test_support;

pub use attach::{
    AttachConfig, AttachFailure, AttachInput, AttachOptions, AttachOutput, ChromePage, ChromeState,
    ChromeTabAction, ClosedReason, ConnectionState, DropReason, InputKind, Notice,
    RemoteBrowserAttach, TimerKind, TimerToken, ViewportRequest,
};
pub use codec::{
    AccessUnitAssembler, AvccUnit, CodecError, NalSplitter, ParameterSets, QueuePush, VideoDrop,
    VideoFrame, VideoOutcome, VideoQueue, VideoTrack, annex_b_to_avcc, split_nal_units,
};
pub use input::{InputCoalescer, InputError};
pub use rest::{
    BrowserEndpoint, BrowserPage, BrowserProfile, BrowserTab, DeleteOutcome, RemoteBrowserError,
};
pub use state::{CursorImage, TabState};
pub use viewport::{Placement, fit_to_window, place};
