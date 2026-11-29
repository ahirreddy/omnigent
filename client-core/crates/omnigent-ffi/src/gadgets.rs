//! Readable gadget directory rows for the native picker.
use crate::client::ClientCore;
use crate::errors::CoreError;
use omnigent_core::gadgets as core;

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

/// One readable gadget.
#[derive(Debug, uniffi::Record)]
pub struct GadgetEntry {
    /// Server ID.
    pub id: String,
    /// Display name.
    pub name: String,
    /// The server allows the viewer to update its data.
    pub write_data: Option<bool>,
    /// Describes who shared this gadget with the viewer.
    #[uniffi(default = None)]
    pub shared_subtitle: Option<String>,
}

/// One directory page.
#[derive(Debug, uniffi::Record)]
pub struct GadgetDirectoryPage {
    /// Entries in server order.
    pub entries: Vec<GadgetEntry>,
    /// Cursor for the next page.
    pub next_cursor: Option<String>,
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
        let page = self
            .sessions()
            .gadget_directory(scope, after.as_deref())
            .await?;
        Ok(GadgetDirectoryPage {
            entries: page
                .entries
                .into_iter()
                .map(|row| GadgetEntry {
                    id: row.id,
                    name: row.name,
                    write_data: row.write_data,
                    shared_subtitle: row.shared_subtitle,
                })
                .collect(),
            next_cursor: page.next_cursor,
        })
    }
}
