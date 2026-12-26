//! Session workspace files: browsing, content, search and changes.

mod chat_image;
mod client;
pub mod content;
pub mod download;
pub mod error;
pub mod media;
pub mod model;
pub mod path;
pub mod request;
pub mod search;

pub use content::{FileBody, FileContent, ImageFormat, SyntaxLanguage};
pub use download::{ByteRange, FileDownload};
pub use error::WorkspaceError;
pub use media::allowed_video_type;
pub use model::{
    ChangeStatus, ChangeTotals, ChangedFileEntry, ChangesList, DirectoryPage, EntryKind,
    PathSearchResult, WorkspaceEntry, WorkspaceEnvironment, sort_for_tree,
};
pub use path::{MAX_PATH_BYTES, PathError, WorkspacePath};
pub use request::{
    ChatImageScope, DEFAULT_ENVIRONMENT_ID, DirectoryQuery, FileDownloadQuery, MAX_DIRECTORY_LIMIT,
    WorkspaceOperation, WorkspaceRequest, WorkspaceResponse,
};
pub use search::{MAX_QUERY_CHARS, MAX_SEARCH_LIMIT, PathSearchQuery, split_globs};

#[cfg(test)]
mod tests;
