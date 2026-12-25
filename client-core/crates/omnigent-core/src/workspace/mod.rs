//! Session workspace files: browsing, content, search and changes.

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
