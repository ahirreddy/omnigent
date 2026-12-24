//! Session workspace files.
//!
//! Directory pages, file content with its preview, path and content search, changed files and
//! per-file diffs. Records mirror `omnigent_core::workspace`; the preview, tree order, grouping,
//! totals and diff are computed by the core.
//!
//! Paths are the core's normalized environment-relative text: no leading slash, `""` for the
//! root. Every path argument is validated by the core before anything is sent.

use omnigent_core::workspace as core;
pub use omnigent_core::workspace::{
    BinaryReason, ChangeStatus as WorkspaceChangeStatus, ChangeTotals as WorkspaceChangeTotals,
    ChangedFileEntry as WorkspaceChangedFile, ContentMatch, ContentSearchFile,
    DataColumnType as WorkspaceDataColumnType, DiffLine, DiffLineKind,
    DirectoryPage as WorkspaceDirectoryPage, EntryKind as WorkspaceEntryKind, FileChangeKind,
    FileDownload as WorkspaceFileDownload, FilePreview, ImageFormat, LineEnding, ModelFormat,
    PathSearchResult as WorkspacePathSearchResult, SplitCell, SplitRow, SpreadsheetFormat,
    SyntaxLanguage, TextPreview, TextRange, VideoChapter, WorkspaceEntry,
};
pub use omnigent_core::workspace_file_link::WorkspaceFileLink;
#[path = "workspace_browse.rs"]
mod browse;
pub use browse::WorkspaceBrowseLocation;

use crate::client::ClientCore;
use crate::errors::CoreError;

/// The kind of a workspace failure; mirrors the Swift `WorkspaceFailure.Kind`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, uniffi::Enum)]
pub enum WorkspaceErrorKind {
    /// Not connected, signed out, or the network failed.
    NotConnected,
    /// A path, identifier or query that cannot be sent, or that the server refused.
    InvalidInput,
    /// The file or directory does not exist.
    NotFound,
    /// The file has no changes this session.
    NotChanged,
    /// The session has no filesystem, or its change list could not be computed.
    Unavailable,
    /// No access to the path.
    Forbidden,
    /// The session's runner is offline.
    RunnerOffline,
    /// Content search is turned off on the server.
    SearchDisabled,
    /// Content search ran but failed (for example an invalid regular expression).
    SearchFailed,
    /// Any other server or decoding failure.
    Server,
}

pub(crate) fn workspace_error(error: core::WorkspaceError) -> CoreError {
    use core::WorkspaceError as E;
    use omnigent_core::SessionError as S;
    let kind = match &error {
        E::InvalidPath(_)
        | E::InvalidIdentifier { .. }
        | E::InvalidQuery { .. }
        | E::Rejected { .. }
        | E::Session(S::InvalidIdentifier { .. }) => WorkspaceErrorKind::InvalidInput,
        E::Session(S::NotConnected | S::Unauthorized { .. } | S::Transport(_) | S::Cancelled) => {
            WorkspaceErrorKind::NotConnected
        }
        E::Session(S::Forbidden) | E::Forbidden { .. } | E::PathUnreachable { .. } => {
            WorkspaceErrorKind::Forbidden
        }
        E::Session(S::SessionNotFound { .. }) | E::Unavailable { .. } => {
            WorkspaceErrorKind::Unavailable
        }
        E::NotFound { .. } => WorkspaceErrorKind::NotFound,
        E::NotChanged { .. } => WorkspaceErrorKind::NotChanged,
        E::ChangesUnavailable { .. } => WorkspaceErrorKind::Unavailable,
        E::ContentSearchDisabled => WorkspaceErrorKind::SearchDisabled,
        E::SearchFailed { .. } => WorkspaceErrorKind::SearchFailed,
        E::RunnerOffline { .. } => WorkspaceErrorKind::RunnerOffline,
        E::Session(_)
        | E::Server { .. }
        | E::UnexpectedKind { .. }
        | E::MalformedResponse { .. } => WorkspaceErrorKind::Server,
    };
    let requires_sign_in = matches!(&error, E::Session(session) if session.requires_sign_in());
    CoreError::Workspace {
        kind,
        message: error.to_string(),
        requires_sign_in,
    }
}

fn path_error(error: core::PathError) -> CoreError {
    workspace_error(core::WorkspaceError::InvalidPath(error))
}

/// The session's changed files.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct WorkspaceChanges {
    /// Entries sorted by path.
    pub files: Vec<WorkspaceChangedFile>,
    /// Totals.
    pub totals: WorkspaceChangeTotals,
    /// The server capped the list.
    pub has_more: bool,
}

/// One environment of a session.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct WorkspaceEnvironment {
    /// Environment id, for example `default`.
    pub id: String,
    /// Display name.
    pub name: Option<String>,
    /// `primary`, ...
    pub role: Option<String>,
    /// The environment type the server reports.
    pub environment_type: Option<String>,
    /// The absolute root on the machine that runs the environment, when reported.
    pub root: Option<String>,
    /// The home directory on that machine, to expand `~` in cited paths, when reported.
    pub home: Option<String>,
    /// Paths outside the root are reachable.
    pub unconfined: Option<bool>,
    /// The session's primary environment.
    pub is_primary: bool,
}

/// A file and its preview.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct WorkspaceFile {
    /// Environment-relative path.
    pub path: String,
    /// The media type the server reported.
    pub content_type: Option<String>,
    /// File size in bytes.
    pub byte_count: u64,
    /// The server returned only part of the file.
    pub truncated: bool,
    /// What to show.
    pub preview: FilePreview,
    /// A `.csv` or `.tsv` file's table, whatever its encoding; `None` for other files and for
    /// a data file with no rows.
    #[uniffi(default)]
    pub data_table: Option<WorkspaceDataTable>,
}

/// One column of a data table.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct WorkspaceDataColumn {
    /// Its name: the header's cell, or `column N` past the header.
    pub name: String,
    /// What it holds.
    pub column_type: WorkspaceDataColumnType,
    /// Each kept row's place in this column's ascending order: 0 for an empty cell, else from 1,
    /// equal cells sharing one. Rows sort by it, then by file order; empty cells stay last.
    pub ranks: Vec<u32>,
}

/// A `.csv` or `.tsv` file as its table preview shows it (web `parseDataTable`).
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct WorkspaceDataTable {
    /// The columns, in file order.
    pub columns: Vec<WorkspaceDataColumn>,
    /// The kept rows, at most 1,000, each as wide as `columns`.
    pub rows: Vec<Vec<String>>,
    /// Data rows in the content, kept or not.
    pub total_rows: u64,
    /// Fields in the widest row, kept or not.
    pub total_columns: u64,
    /// How the bytes were decoded: `utf-8`, `utf-16le`, `utf-16be` or `windows-1252`.
    pub encoding: String,
    /// The format or non-UTF-8 encoding the summary names, for example `windows-1252` or
    /// `Parquet`; empty for UTF-8 delimited text.
    #[uniffi(default)]
    pub description: String,
    /// Text past the preview's budget was cut from a column name or the first row.
    #[uniffi(default)]
    pub text_cut: bool,
    /// The server sent only the start of the file, so `total_rows` is a lower bound.
    pub truncated: bool,
}

fn data_table(table: &core::DataTable) -> WorkspaceDataTable {
    let count = |count: usize| u64::try_from(count).unwrap_or(u64::MAX);
    WorkspaceDataTable {
        columns: table
            .header
            .iter()
            .zip(&table.column_types)
            .enumerate()
            .map(|(index, (name, column_type))| WorkspaceDataColumn {
                name: name.clone(),
                column_type: *column_type,
                ranks: table.column_ranks(index),
            })
            .collect(),
        rows: table.rows.clone(),
        total_rows: count(table.total_rows),
        total_columns: count(table.total_columns),
        encoding: table.encoding.clone(),
        description: table.description.clone(),
        text_cut: table.text_cut,
        truncated: table.truncated,
    }
}

/// `text`, edited UTF-8 content of the data file `path`, as its table; `None` without rows.
#[uniffi::export]
#[must_use]
pub fn workspace_data_table(text: String, path: String) -> Option<WorkspaceDataTable> {
    let text = text.strip_prefix('\u{feff}').unwrap_or(&text);
    core::parse_data_table(text, &path, "utf-8").map(|table| data_table(&table))
}

/// The table of records the app read from a workbook sheet or a Parquet file (web
/// `tableFromRecords`): the first record is the header. `None` without one.
#[uniffi::export]
#[must_use]
pub fn workspace_data_table_from_records(
    records: Vec<Vec<String>>,
    total_rows: u64,
    total_columns: u64,
    description: String,
    text_cut: bool,
) -> Option<WorkspaceDataTable> {
    let count = |count: u64| usize::try_from(count).unwrap_or(usize::MAX);
    core::table_from_records(
        records,
        count(total_rows),
        count(total_columns),
        &description,
        text_cut,
    )
    .map(|table| data_table(&table))
}

/// Whether `path` opens on a table (web `isDataTablePath`): a `.csv` or `.tsv` file.
#[uniffi::export]
#[must_use]
pub fn is_workspace_data_table(path: String) -> bool {
    core::is_data_table_path(&path)
}

/// A file's bytes as the server returned them, for sharing or previewing outside the app.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct WorkspaceFileBytes {
    /// Environment-relative path.
    pub path: String,
    /// The media type the server reported.
    pub content_type: Option<String>,
    /// The server returned only part of the file.
    pub truncated: bool,
    /// The content: UTF-8 text re-encoded, or the bytes of a binary file.
    pub bytes: Vec<u8>,
}

/// Lines whose text matched a content search, grouped by file.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct ContentSearchResult {
    /// Files in the order their first match arrived.
    pub files: Vec<ContentSearchFile>,
    /// The server stopped at the limit.
    pub truncated: bool,
    /// A server warning to show next to the results.
    pub warning: Option<String>,
}

/// A file-name search.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct PathSearchQuery {
    /// The text to find in names and paths.
    pub query: String,
    /// The directory to search under; `""` for the root.
    #[uniffi(default)]
    pub under: String,
    /// Globs a match must satisfy.
    #[uniffi(default)]
    pub include: Vec<String>,
    /// Globs that exclude a match.
    #[uniffi(default)]
    pub exclude: Vec<String>,
    /// The most matches; `None` for the server maximum.
    #[uniffi(default)]
    pub limit: Option<u32>,
}

/// A content search.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct ContentSearchQuery {
    /// The text or pattern.
    pub query: String,
    /// Match case.
    #[uniffi(default)]
    pub case_sensitive: bool,
    /// `query` is a regular expression.
    #[uniffi(default)]
    pub regex: bool,
    /// Globs a file must satisfy.
    #[uniffi(default)]
    pub include: Vec<String>,
    /// Globs that exclude a file.
    #[uniffi(default)]
    pub exclude: Vec<String>,
    /// The most matches; `None` for the server maximum.
    #[uniffi(default)]
    pub limit: Option<u32>,
}

/// One hunk.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct DiffHunk {
    /// First old line.
    pub old_start: u64,
    /// Old line count.
    pub old_count: u64,
    /// First new line.
    pub new_start: u64,
    /// New line count.
    pub new_count: u64,
    /// The section heading after `@@`, if any.
    pub section: String,
    /// `@@ -a,b +c,d @@ section`.
    pub header: String,
    /// The lines.
    pub lines: Vec<DiffLine>,
}

/// One file's diff.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct FileDiff {
    /// The path before.
    pub old_path: Option<String>,
    /// The path after.
    pub new_path: Option<String>,
    /// How it changed.
    pub change: FileChangeKind,
    /// Hunks.
    pub hunks: Vec<DiffHunk>,
    /// Side-by-side rows.
    pub split_rows: Vec<SplitRow>,
    /// Added lines.
    pub added: u64,
    /// Removed lines.
    pub removed: u64,
    /// A binary file: no hunks.
    pub binary: bool,
    /// The diff is approximate (the edit was too costly to minimise).
    pub approximate: bool,
    /// Too large to diff: no hunks.
    pub too_large: bool,
    /// The path to show.
    pub display_path: String,
    /// No differences.
    pub is_identical: bool,
}

impl From<core::FileDiff> for FileDiff {
    fn from(diff: core::FileDiff) -> Self {
        let stats = diff.stats();
        let split_rows = diff.side_by_side();
        Self {
            display_path: diff.display_path().to_owned(),
            is_identical: diff.is_identical(),
            change: diff.change,
            hunks: diff
                .hunks
                .into_iter()
                .map(|hunk| DiffHunk {
                    header: hunk.header(),
                    old_start: hunk.old_start,
                    old_count: hunk.old_count,
                    new_start: hunk.new_start,
                    new_count: hunk.new_count,
                    section: hunk.section,
                    lines: hunk.lines,
                })
                .collect(),
            split_rows,
            added: stats.added,
            removed: stats.removed,
            old_path: diff.old_path,
            new_path: diff.new_path,
            binary: diff.binary,
            approximate: diff.approximate,
            too_large: diff.too_large,
        }
    }
}

fn environment(environment: core::WorkspaceEnvironment) -> WorkspaceEnvironment {
    WorkspaceEnvironment {
        is_primary: environment.is_primary(),
        id: environment.id,
        name: environment.name,
        role: environment.role,
        environment_type: environment.environment_type,
        root: environment.root,
        home: environment.home,
        unconfined: environment.unconfined,
    }
}

pub(crate) fn changes(list: &core::ChangesList) -> WorkspaceChanges {
    WorkspaceChanges {
        files: list.sorted_by_path(),
        totals: list.totals(),
        has_more: list.has_more,
    }
}

fn content_result(result: &core::ContentSearchResult) -> ContentSearchResult {
    ContentSearchResult {
        files: result.files(),
        truncated: result.truncated,
        warning: result.warning.clone(),
    }
}

fn parse(path: &str) -> Result<core::WorkspacePath, CoreError> {
    core::WorkspacePath::parse(path).map_err(path_error)
}

/// What saving an edited file did.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum WorkspaceSave {
    /// The new content was written.
    Saved {
        /// The save created the file.
        created: bool,
    },
    /// The file changed since it was read, so nothing was written.
    Conflict {
        /// Its text now; `None` when it was deleted or is no longer readable text.
        latest: Option<String>,
    },
}

impl From<core::FileSave> for WorkspaceSave {
    fn from(save: core::FileSave) -> Self {
        match save {
            core::FileSave::Saved(written) => Self::Saved {
                created: written.created,
            },
            core::FileSave::Conflict { latest } => Self::Conflict { latest },
        }
    }
}

fn parse_file(path: &str) -> Result<core::WorkspacePath, CoreError> {
    core::WorkspacePath::parse_file(path).map_err(path_error)
}

/// The normalized form of an environment-relative path, or why it cannot be sent.
///
/// # Errors
///
/// [`CoreError::Workspace`] kind `InvalidInput`.
#[uniffi::export]
pub fn normalize_workspace_path(path: String) -> Result<String, CoreError> {
    parse(&path).map(|path| path.as_str().to_owned())
}

/// The absolute location of `path` under the environment `root` the server reported, for
/// "Reveal in Finder" or "Copy absolute path". Only meaningful on the machine running the
/// environment.
///
/// # Errors
///
/// [`CoreError::Workspace`] kind `InvalidInput` for a path that cannot be inside the workspace.
#[uniffi::export]
pub fn absolute_location(root: String, path: String) -> Result<String, CoreError> {
    Ok(core::absolute_location(&root, &parse(&path)?))
}

/// The type a downloaded video plays as (web `allowedVideoType`), or `None` when the player does
/// not accept it.
#[uniffi::export]
#[must_use]
pub fn workspace_video_type(content_type: Option<String>, path: String) -> Option<String> {
    core::allowed_video_type(content_type.as_deref(), &path).map(str::to_owned)
}

/// Whether `path` plays as a video (web `isVideoFile`), by `content_type` first, else its name.
#[uniffi::export]
#[must_use]
pub fn is_workspace_video(path: String, content_type: Option<String>) -> bool {
    core::is_video_file(&path, content_type.as_deref())
}

/// The chapters file of the recording at `path` (`<path>.chapters.vtt`).
#[uniffi::export]
#[must_use]
pub fn video_chapters_path(path: String) -> String {
    format!("{path}{}", core::CHAPTERS_SUFFIX)
}

/// The chapters a recording's `WebVTT` file lists, by start (web `parseVideoChapters`).
#[uniffi::export]
#[must_use]
pub fn parse_video_chapters(text: String) -> Vec<VideoChapter> {
    core::parse_video_chapters(&text)
}

/// The globs of a comma- or whitespace-separated filter field.
#[must_use]
#[uniffi::export]
pub fn split_workspace_globs(raw: String) -> Vec<String> {
    core::split_globs(&raw)
}

/// Parses `git diff` or plain unified-diff text into one diff per file.
///
/// # Errors
///
/// [`CoreError::Decode`] with the line that could not be read.
#[uniffi::export]
pub fn parse_unified_diff(patch: String) -> Result<Vec<FileDiff>, CoreError> {
    core::parse_unified(&patch)
        .map(|diffs| diffs.into_iter().map(Into::into).collect())
        .map_err(|error| CoreError::Decode {
            message: error.to_string(),
        })
}

/// The diff of `before` and `after` (either absent for an added or deleted file).
#[must_use]
#[uniffi::export]
pub fn diff_workspace_texts(
    old_path: Option<String>,
    new_path: Option<String>,
    before: Option<String>,
    after: Option<String>,
) -> FileDiff {
    core::diff_texts(
        old_path.as_deref(),
        new_path.as_deref(),
        before.as_deref(),
        after.as_deref(),
        &core::DiffOptions::default(),
    )
    .into()
}

#[uniffi::export]
impl ClientCore {
    /// The GitHub link for a file, when the server can identify its pushed repository.
    ///
    /// # Errors
    ///
    /// Returns an error if the workspace could not be read.
    pub async fn workspace_file_link(
        &self,
        session_id: String,
        path: String,
    ) -> Result<Option<WorkspaceFileLink>, CoreError> {
        self.sessions()
            .workspace_file_link(&session_id, &path)
            .await
            .map_err(CoreError::from)
    }

    /// The session's environments.
    ///
    /// # Errors
    ///
    /// [`CoreError::Workspace`].
    pub async fn workspace_environments(
        &self,
        session_id: String,
    ) -> Result<Vec<WorkspaceEnvironment>, CoreError> {
        self.sessions()
            .workspace_environments(&session_id)
            .await
            .map(|environments| environments.into_iter().map(environment).collect())
            .map_err(workspace_error)
    }

    /// One environment, including its absolute root when the server reports it.
    ///
    /// # Errors
    ///
    /// [`CoreError::Workspace`].
    pub async fn workspace_environment(
        &self,
        session_id: String,
        environment_id: String,
    ) -> Result<WorkspaceEnvironment, CoreError> {
        self.sessions()
            .workspace_environment(&session_id, &environment_id)
            .await
            .map(environment)
            .map_err(workspace_error)
    }

    /// One page of the directory `path` (`""` for the root), in tree order. `after` is the
    /// previous page's `next_cursor`; `limit` defaults to the server maximum.
    ///
    /// # Errors
    ///
    /// [`CoreError::Workspace`]; kind `Server` when `path` is a file.
    pub async fn list_workspace_directory(
        &self,
        session_id: String,
        environment_id: String,
        path: String,
        after: Option<String>,
        limit: Option<u32>,
    ) -> Result<WorkspaceDirectoryPage, CoreError> {
        self.browse_location(session_id, environment_id, parse(&path)?)
            .list(after, limit)
            .await
    }

    /// The file `path` and its preview (text with its facts, an image, or why it is binary).
    ///
    /// # Errors
    ///
    /// [`CoreError::Workspace`]; kind `InvalidInput` for the root, `Server` for a directory.
    pub async fn read_workspace_file(
        &self,
        session_id: String,
        environment_id: String,
        path: String,
    ) -> Result<WorkspaceFile, CoreError> {
        self.browse_location(session_id, environment_id, parse_file(&path)?)
            .file()
            .await
    }

    /// The bytes of an automatically previewed chat image.
    ///
    /// # Errors
    ///
    /// The server must authorize the file and confirm its read scope.
    pub async fn read_chat_image(
        &self,
        session_id: String,
        environment_id: String,
        path: String,
    ) -> Result<Vec<u8>, CoreError> {
        self.sessions()
            .read_chat_image(&session_id, &environment_id, &path)
            .await
            .map_err(workspace_error)
    }

    /// The file `path`'s content as bytes, for sharing it or opening it in another app.
    ///
    /// # Errors
    ///
    /// [`CoreError::Workspace`]; kind `InvalidInput` for the root, `Server` for a directory.
    pub async fn read_workspace_file_bytes(
        &self,
        session_id: String,
        environment_id: String,
        path: String,
    ) -> Result<WorkspaceFileBytes, CoreError> {
        self.browse_location(session_id, environment_id, parse_file(&path)?)
            .bytes()
            .await
    }

    /// The file `path`'s raw bytes without the read cap: the whole file, or `length` bytes from
    /// `offset` when both are given (a video's ranged reads).
    ///
    /// # Errors
    ///
    /// [`CoreError::Workspace`]; kind `InvalidInput` for the root, an empty range or one past the
    /// end, `RunnerOffline` when the runner cannot serve downloads.
    pub async fn download_workspace_file(
        &self,
        session_id: String,
        environment_id: String,
        path: String,
        offset: Option<u64>,
        length: Option<u64>,
    ) -> Result<WorkspaceFileDownload, CoreError> {
        self.browse_location(session_id, environment_id, parse_file(&path)?)
            .download(offset, length)
            .await
    }

    /// Saves `content` as the file `path`. With `base` (the text the edit started from), the
    /// file is read first and a change by someone else since is returned as a conflict, with
    /// nothing written; without it the file is overwritten.
    ///
    /// # Errors
    ///
    /// [`CoreError::Workspace`]; kind `Forbidden` without edit access.
    pub async fn save_workspace_file(
        &self,
        session_id: String,
        environment_id: String,
        path: String,
        content: String,
        base: Option<String>,
    ) -> Result<WorkspaceSave, CoreError> {
        self.browse_location(session_id, environment_id, parse_file(&path)?)
            .save(content, base)
            .await
    }

    /// Files whose name or path contains the query.
    ///
    /// # Errors
    ///
    /// [`CoreError::Workspace`].
    pub async fn search_workspace_paths(
        &self,
        session_id: String,
        environment_id: String,
        query: PathSearchQuery,
    ) -> Result<WorkspacePathSearchResult, CoreError> {
        self.browse_location(session_id, environment_id, parse(&query.under)?)
            .search(query.query, query.include, query.exclude, query.limit)
            .await
    }

    /// Lines whose text matches the query, grouped by file.
    ///
    /// # Errors
    ///
    /// [`CoreError::Workspace`]; kind `SearchFailed` when the search failed (an invalid regular
    /// expression) and `SearchDisabled` when the server has the feature off.
    pub async fn search_workspace_content(
        &self,
        session_id: String,
        environment_id: String,
        query: ContentSearchQuery,
    ) -> Result<ContentSearchResult, CoreError> {
        let mut search = core::ContentSearchQuery::new(query.query);
        search.case_sensitive = query.case_sensitive;
        search.regex = query.regex;
        search.include = query.include;
        search.exclude = query.exclude;
        if let Some(limit) = query.limit {
            search.limit = limit;
        }
        self.sessions()
            .search_workspace_content(&session_id, &environment_id, search)
            .await
            .map(|result| content_result(&result))
            .map_err(workspace_error)
    }

    /// Every file changed this session, sorted by path, with totals.
    ///
    /// # Errors
    ///
    /// [`CoreError::Workspace`]; kind `Unavailable` when git failed.
    pub async fn workspace_changes(
        &self,
        session_id: String,
        environment_id: String,
    ) -> Result<WorkspaceChanges, CoreError> {
        self.sessions()
            .workspace_changes(&session_id, &environment_id)
            .await
            .map(|list| changes(&list))
            .map_err(workspace_error)
    }

    /// The diff of the changed file `path`, computed by the core from the server's before and
    /// after text, with side-by-side rows.
    ///
    /// # Errors
    ///
    /// [`CoreError::Workspace`]; kind `NotChanged` for a file with no changes.
    pub async fn workspace_file_diff(
        &self,
        session_id: String,
        environment_id: String,
        path: String,
    ) -> Result<FileDiff, CoreError> {
        self.sessions()
            .workspace_file_diff(&session_id, &environment_id, parse_file(&path)?)
            .await
            .map(|content| content.diff(&core::DiffOptions::default()).into())
            .map_err(workspace_error)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    #[allow(clippy::too_many_lines, reason = "one case per error kind")]
    fn workspace_errors_keep_their_kind() {
        use omnigent_core::workspace::WorkspaceError as E;
        let cases = [
            (
                E::InvalidPath(omnigent_core::workspace::PathError::Traversal),
                WorkspaceErrorKind::InvalidInput,
            ),
            (
                E::Session(omnigent_core::SessionError::NotConnected),
                WorkspaceErrorKind::NotConnected,
            ),
            (
                E::NotFound {
                    path: "a".into(),
                    message: "gone".into(),
                },
                WorkspaceErrorKind::NotFound,
            ),
            (
                E::NotChanged { path: "a".into() },
                WorkspaceErrorKind::NotChanged,
            ),
            (
                E::RunnerOffline {
                    message: "offline".into(),
                },
                WorkspaceErrorKind::RunnerOffline,
            ),
            (E::ContentSearchDisabled, WorkspaceErrorKind::SearchDisabled),
            (
                E::SearchFailed {
                    message: "regex".into(),
                },
                WorkspaceErrorKind::SearchFailed,
            ),
            (
                E::PathUnreachable {
                    message: "outside".into(),
                    reachable_roots: vec!["/w".into()],
                },
                WorkspaceErrorKind::Forbidden,
            ),
            (
                E::ChangesUnavailable {
                    message: "git".into(),
                },
                WorkspaceErrorKind::Unavailable,
            ),
            (
                E::MalformedResponse { detail: "x".into() },
                WorkspaceErrorKind::Server,
            ),
        ];
        for (error, expected) in cases {
            let message = error.to_string();
            let CoreError::Workspace {
                kind,
                message: shown,
                requires_sign_in,
            } = workspace_error(error)
            else {
                panic!("not a workspace error");
            };
            assert_eq!(kind, expected, "{message}");
            assert_eq!(shown, message);
            assert_eq!(
                requires_sign_in,
                expected == WorkspaceErrorKind::NotConnected,
                "{message}"
            );
        }
        let CoreError::Workspace {
            requires_sign_in, ..
        } = workspace_error(E::Session(omnigent_core::SessionError::Unauthorized {
            reason: None,
        }))
        else {
            panic!("not a workspace error");
        };
        assert!(requires_sign_in);
    }

    #[test]
    fn paths_are_validated_before_any_request() {
        assert_eq!(
            normalize_workspace_path("src//lib.rs".into()).ok(),
            Some("src/lib.rs".into())
        );
        assert!(matches!(
            normalize_workspace_path("../etc".into()),
            Err(CoreError::Workspace {
                kind: WorkspaceErrorKind::InvalidInput,
                ..
            })
        ));
        assert_eq!(
            absolute_location("/work/repo/".into(), "src/main.rs".into()).ok(),
            Some("/work/repo/src/main.rs".into())
        );
        assert_eq!(
            absolute_location("/work/repo".into(), String::new()).ok(),
            Some("/work/repo".into())
        );
    }

    #[test]
    fn diffs_carry_stats_and_side_by_side_rows() {
        let diff = diff_workspace_texts(
            Some("a.txt".into()),
            Some("a.txt".into()),
            Some("one\ntwo\n".into()),
            Some("one\nthree\n".into()),
        );
        assert_eq!((diff.added, diff.removed), (1, 1));
        assert!(!diff.is_identical);
        assert_eq!(diff.display_path, "a.txt");
        assert!(matches!(
            diff.split_rows.first(),
            Some(SplitRow::Hunk { .. })
        ));
        assert!(diff.hunks[0].header.starts_with("@@ "));
        let parsed =
            parse_unified_diff("--- a/x\n+++ b/x\n@@ -1 +1 @@\n-old\n+new\n".into()).unwrap();
        assert_eq!(parsed.len(), 1);
        assert_eq!((parsed[0].added, parsed[0].removed), (1, 1));
    }
}
