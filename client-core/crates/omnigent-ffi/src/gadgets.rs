//! Readable gadget directory rows for the native picker.

use omnigent_core::gadgets as core;
pub use omnigent_core::gadgets::{GadgetDirectoryPage, GadgetEntry};

use crate::client::ClientCore;
use crate::errors::CoreError;

/// A directory the signed-in viewer may browse.
#[derive(Debug, uniffi::Enum)]
pub enum GadgetDirectory {
    /// The viewer's own gadgets.
    Owned,
    /// Gadgets shared with the viewer.
    Shared,
    /// Gadgets the viewer pinned.
    Pinned,
    /// Gadgets linked to a session for this viewer.
    Session {
        /// Session whose linked gadgets are shown.
        id: String,
    },
}

#[uniffi::export]
impl ClientCore {
    /// Reads this viewer's gadget directory, including granted shared and linked sessions.
    ///
    /// # Errors
    /// Session, transport, access and response errors from the server.
    pub async fn gadget_directory(
        &self,
        directory: GadgetDirectory,
        after: Option<String>,
    ) -> Result<GadgetDirectoryPage, CoreError> {
        let scope = match &directory {
            GadgetDirectory::Owned => core::GadgetDirectory::Owned,
            GadgetDirectory::Pinned => core::GadgetDirectory::Pinned,
            GadgetDirectory::Shared => core::GadgetDirectory::Shared,
            GadgetDirectory::Session { id } => core::GadgetDirectory::Session(id),
        };
        self.sessions()
            .gadget_directory(scope, after.as_deref())
            .await
            .map_err(CoreError::from)
    }
}
