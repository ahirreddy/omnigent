//! Omnigent wire models shared by the native and web clients.

#![allow(
    missing_docs,
    clippy::missing_errors_doc,
    reason = "wire protocol models and typed error enums mirror documented server contracts"
)]
#![cfg_attr(not(feature = "uniffi"), forbid(unsafe_code))]
#![cfg_attr(
    feature = "uniffi",
    allow(
        clippy::multiple_crate_versions,
        reason = "uniffi 0.32 depends on both syn 2 and syn 3; not fixable from this workspace"
    )
)]

pub mod content;
pub mod display;
pub mod elicitation;
pub mod error;
pub mod events;
pub mod field;
pub mod goal;
pub mod items;
pub mod manifest;
pub mod native_tools;
pub mod page;
pub mod question_reply;
pub mod remote_browser;
pub mod sessions;
pub mod system_message;
#[cfg(test)]
#[allow(clippy::redundant_pub_crate, reason = "shared by sibling test modules")]
mod test_support;
mod wire_enum;
pub use content::{AttachmentKind, AttachmentPart, ContentPart, TextPartKind};
pub use elicitation::{
    ElicitationAction, ElicitationLookup, ElicitationMode, ElicitationParams, ElicitationRequest,
    ElicitationResolution, ElicitationResolved, ElicitationResult, ElicitationValue,
};
pub use error::{DecodeError, FromWire};
pub use events::ServerStreamEvent;
pub use field::Field;
pub use items::{ConversationItem, ItemData, ItemStatus, MessageRole};
pub use manifest::{AuthMode, ManifestAuth, ManifestUi, ServerManifest};
pub use native_tools::{NativeToolItem, NativeToolKind};
pub use page::{Page, PageBoundary, PageCursorError};
pub use sessions::{
    ItemPage, SessionFamily, SessionList, SessionListItem, SessionPermissions, SessionSnapshot,
    SessionStatus,
};
#[cfg(feature = "uniffi")]
uniffi::setup_scaffolding!();
