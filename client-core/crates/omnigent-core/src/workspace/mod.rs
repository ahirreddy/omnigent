//! Session workspace files: browsing, content, search and changes.
//!
//! Everything a files panel needs from the server, sans-IO:
//!
//! - [`path`]: [`WorkspacePath`], a normalized environment-relative path that cannot leave the
//!   root. Every path sent or received goes through it.
//! - [`request`]: [`WorkspaceRequest`], a validated request for one route, built into an
//!   `HttpRequest` and decoded from the `HttpResponse` with the workspace status policy.
//! - [`model`], [`content`] and [`search`]: the decoded records: directory pages with cursors,
//!   file content with binary, image, PDF, video and syntax detection ([`media`]), path search,
//!   content search with UTF-16 and UTF-8 match ranges, changed files, environments and session
//!   files.
//! - [`data_table`]: the table preview of `.csv` and `.tsv` files, with column types and sort
//!   ranks.
//! - [`download`]: a file's raw bytes, whole or one byte range, without the read cap.
//! - [`diff`]: a unified-diff model computed from the server's before/after text (pure Rust
//!   Myers) or parsed from a patch, with hunks, stats and side-by-side rows.
//! - [`error`]: [`WorkspaceError`], which keeps the server's reason for every failure.
//!
//! [`ClientCore`](crate::ClientCore) sends these through the host transport; see
//! `ClientCore::workspace` and the typed wrappers (`list_workspace_directory`,
//! `read_workspace_file`, `save_workspace_file`, `search_workspace_paths`, `search_workspace_content`,
//! `workspace_changes`, `workspace_file_diff`, `workspace_environments`, `session_files`).
//!
//! The ground truth is the server: `omnigent/server/routes/sessions/routes_resources.py` and the
//! runner's `omnigent/runner/resource_routes.py`, `environment_filesystem.py` and
//! `content_search.py`. Recorded responses are in `client-core/fixtures/workspace/`.

mod chat_image;
mod client;
pub mod content;
pub mod data_table;
pub mod diff;
pub mod download;
pub mod error;
pub mod media;
pub mod model;
pub mod path;
pub mod request;
pub mod search;

pub use content::{
    BinaryReason, FileBody, FileContent, FilePreview, ImageFormat, LineEnding, PreviewLimits,
    SERVER_READ_CAP_BYTES, SyntaxLanguage, TextPreview, line_count,
};
pub use data_table::{
    DataColumnType, DataTable, SpreadsheetFormat, compare_cells, decode_data_file, file_data_table,
    is_data_table_path, parse_data_table, spreadsheet_format, table_from_records,
};
pub use diff::{
    DiffHunk, DiffLine, DiffLineKind, DiffOptions, DiffParseError, DiffStats, FileChangeKind,
    FileDiff, SplitCell, SplitRow, diff_texts, parse_unified,
};
pub use download::{ByteRange, FileDownload};
pub use error::WorkspaceError;
pub use media::{
    CHAPTERS_SUFFIX, ModelFormat, VideoChapter, allowed_video_type, is_pdf_file, is_video_file,
    model_format, parse_video_chapters,
};
pub use model::{
    ChangeStatus, ChangeTotals, ChangedFileEntry, ChangesList, DirectoryPage, EntryKind,
    FileDiffContent, FileSave, FileWritten, PathSearchResult, SessionFile, SessionFilesPage,
    WorkspaceEntry, WorkspaceEnvironment, sort_for_tree,
};
pub use path::{MAX_PATH_BYTES, PathError, WorkspacePath, absolute_location};
pub use request::{
    ChatImageScope, DEFAULT_ENVIRONMENT_ID, DirectoryQuery, FileDownloadQuery, FileWrite,
    MAX_DIRECTORY_LIMIT, SessionFilesQuery, WorkspaceOperation, WorkspaceRequest,
    WorkspaceResponse,
};
pub use search::{
    ContentMatch, ContentSearchFile, ContentSearchQuery, ContentSearchResult, MAX_QUERY_CHARS,
    MAX_SEARCH_LIMIT, PathSearchQuery, TextRange, split_globs, utf16_to_utf8,
};

#[cfg(test)]
mod tests;
