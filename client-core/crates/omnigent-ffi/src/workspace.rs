//! Session workspace files, host browsing, comparison diffs, and Parquet LZO decoding.

use std::sync::{Arc, Weak};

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
use omnigent_core::workspace_comparison::ComparisonSnapshot;
pub use omnigent_core::workspace_comparison::{
    ComparisonCapabilities as WorkspaceComparisonCapabilities,
    RevisionSources as WorkspaceRevisionSources, RevisionSuggestion as WorkspaceRevisionSuggestion,
};
pub use omnigent_core::workspace_file_link::WorkspaceFileLink;

use crate::client::{ClientCore, Inner};
use crate::engine::lock;
use crate::errors::CoreError;
use crate::macros::{
    export_fns, export_impl, ffi_enums, ffi_records, map_struct, map_vec, session_methods,
    struct_from,
};
use crate::runtime::Sessions;

const MAX_LZO_PAGE_BYTES: usize = 64 * 1024 * 1024;

ffi_enums! {
    /// The kind of a workspace failure.
    [Clone, Copy, PartialEq, Eq, Hash]
    pub enum WorkspaceErrorKind {
        NotConnected, InvalidInput, NotFound, NotChanged, Unavailable, Forbidden,
        RunnerOffline, SearchDisabled, SearchFailed, Server,
    }
    /// Outcome of saving an edited workspace file.
    pub enum WorkspaceSave { Saved { created: bool }, Conflict { latest: Option<String> } }
}

ffi_records! {
    /// Changed files and diff totals for a session.
    pub struct WorkspaceChanges {
        files: Vec<WorkspaceChangedFile>, totals: WorkspaceChangeTotals, has_more: bool,
    }
    /// One environment of a session.
    pub struct WorkspaceEnvironment {
        id: String, name: Option<String>, role: Option<String>, environment_type: Option<String>,
        root: Option<String>, home: Option<String>, unconfined: Option<bool>, is_primary: bool,
    }
    /// A file and its preview.
    pub struct WorkspaceFile {
        path: String, content_type: Option<String>, byte_count: u64, truncated: bool,
        preview: FilePreview,
        #[uniffi(default)] data_table: Option<WorkspaceDataTable>,
    }
    /// One column of a data table preview.
    pub struct WorkspaceDataColumn {
        name: String, column_type: WorkspaceDataColumnType, ranks: Vec<u32>,
    }
    /// Parsed tabular preview of a data file.
    pub struct WorkspaceDataTable {
        columns: Vec<WorkspaceDataColumn>, rows: Vec<Vec<String>>,
        total_rows: u64, total_columns: u64, encoding: String,
        #[uniffi(default)] description: String,
        #[uniffi(default)] text_cut: bool,
        truncated: bool,
    }
    /// Raw file bytes returned for sharing or external preview.
    pub struct WorkspaceFileBytes {
        path: String, content_type: Option<String>, truncated: bool, bytes: Vec<u8>,
    }
    /// Content search matches grouped by file.
    pub struct ContentSearchResult {
        files: Vec<ContentSearchFile>, truncated: bool, warning: Option<String>,
    }
    /// Parameters for a file-name search.
    pub struct PathSearchQuery {
        query: String,
        #[uniffi(default)] under: String,
        #[uniffi(default)] include: Vec<String>,
        #[uniffi(default)] exclude: Vec<String>,
        #[uniffi(default)] limit: Option<u32>,
    }
    /// Parameters for a content search.
    pub struct ContentSearchQuery {
        query: String,
        #[uniffi(default)] case_sensitive: bool,
        #[uniffi(default)] regex: bool,
        #[uniffi(default)] include: Vec<String>,
        #[uniffi(default)] exclude: Vec<String>,
        #[uniffi(default)] limit: Option<u32>,
    }
    /// One unified-diff hunk.
    pub struct DiffHunk {
        old_start: u64, old_count: u64, new_start: u64, new_count: u64,
        section: String, header: String, lines: Vec<DiffLine>,
    }
    /// One file's unified and side-by-side diff.
    pub struct FileDiff {
        old_path: Option<String>, new_path: Option<String>, change: FileChangeKind,
        hunks: Vec<DiffHunk>, split_rows: Vec<SplitRow>, added: u64, removed: u64,
        binary: bool, approximate: bool, too_large: bool, display_path: String, is_identical: bool,
    }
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
        E::Session(S::SessionNotFound { .. })
        | E::Unavailable { .. }
        | E::ChangesUnavailable { .. } => WorkspaceErrorKind::Unavailable,
        E::NotFound { .. } => WorkspaceErrorKind::NotFound,
        E::NotChanged { .. } => WorkspaceErrorKind::NotChanged,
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

fn comparison_error(error: omnigent_core::SessionError) -> CoreError {
    workspace_error(error.into())
}

fn path_error(error: core::PathError) -> CoreError {
    workspace_error(core::WorkspaceError::InvalidPath(error))
}

fn parse(path: &str) -> Result<core::WorkspacePath, CoreError> {
    core::WorkspacePath::parse(path).map_err(path_error)
}

fn parse_file(path: &str) -> Result<core::WorkspacePath, CoreError> {
    core::WorkspacePath::parse_file(path).map_err(path_error)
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

fn changes(list: &core::ChangesList) -> WorkspaceChanges {
    WorkspaceChanges {
        files: list.sorted_by_path(),
        totals: list.totals(),
        has_more: list.has_more,
    }
}

impl From<core::FileDiff> for FileDiff {
    fn from(diff: core::FileDiff) -> Self {
        let (stats, split_rows, display_path, is_identical) = (
            diff.stats(),
            diff.side_by_side(),
            diff.display_path().to_owned(),
            diff.is_identical(),
        );
        map_struct!(diff => Self {
            same: [change, old_path, new_path, binary, approximate, too_large],
            set: {
                display_path: display_path,
                is_identical: is_identical,
                hunks: diff
                    .hunks
                    .into_iter()
                    .map(|hunk| {
                        let header = hunk.header();
                        map_struct!(hunk => DiffHunk {
                            same: [old_start, old_count, new_start, new_count, section, lines],
                            set: { header: header },
                        })
                    })
                    .collect(),
                split_rows: split_rows,
                added: stats.added,
                removed: stats.removed,
            },
        })
    }
}

struct_from!(core::WorkspaceEnvironment => WorkspaceEnvironment {
    same: [id, name, role, environment_type, root, home, unconfined],
    pre(environment): { is_primary: environment.is_primary() },
});

impl From<core::ChangesList> for WorkspaceChanges {
    fn from(list: core::ChangesList) -> Self {
        changes(&list)
    }
}

impl From<core::ContentSearchResult> for ContentSearchResult {
    fn from(result: core::ContentSearchResult) -> Self {
        Self {
            files: result.files(),
            truncated: result.truncated,
            warning: result.warning,
        }
    }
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

fn take_lzo_length(input: &mut &[u8]) -> Option<usize> {
    let (bytes, rest) = input.split_first_chunk::<4>()?;
    *input = rest;
    usize::try_from(u32::from_be_bytes(*bytes)).ok()
}

fn decompress_hadoop_blocks(mut input: &[u8], mut output: &mut [u8]) -> Option<()> {
    while !input.is_empty() {
        let length = take_lzo_length(&mut input)?;
        let mut block = output.split_off_mut(..length)?;
        if block.is_empty() {
            return (input.is_empty() && output.is_empty()).then_some(());
        }
        while !block.is_empty() {
            let length = take_lzo_length(&mut input)?;
            let compressed = input.split_off(..length)?;
            let written = lzokay::decompress::decompress(compressed, block).ok()?;
            if written == 0 {
                return None;
            }
            block = block.get_mut(written..)?;
        }
    }
    output.is_empty().then_some(())
}

export_fns! {
    /// Parses edited UTF-8 delimited text into a table preview.
    fn workspace_data_table(text: String, path: String) -> Option<WorkspaceDataTable> =>
        core::parse_data_table(text.strip_prefix('\u{feff}').unwrap_or(&text), &path, "utf-8").map(|t| data_table(&t));
    /// Builds a data table preview from workbook or Parquet records.
    fn workspace_data_table_from_records(
        records: Vec<Vec<String>>, total_rows: u64, total_columns: u64, description: String, text_cut: bool,
    ) -> Option<WorkspaceDataTable> => {
        let count = |n: u64| usize::try_from(n).unwrap_or(usize::MAX);
        core::table_from_records(records, count(total_rows), count(total_columns), &description, text_cut).map(|t| data_table(&t))
    };
    /// Returns the normalized form of an environment-relative path.
    fn normalize_workspace_path(path: String) -> Result<String, CoreError> => parse(&path).map(|p| p.as_str().to_owned());
    /// Resolves `path` under an environment `root`.
    fn absolute_location(root: String, path: String) -> Result<String, CoreError> => Ok(core::absolute_location(&root, &parse(&path)?));
    /// Returns the MIME type a downloaded video plays as, if supported.
    fn workspace_video_type(content_type: Option<String>, path: String) -> Option<String>
        => core::allowed_video_type(content_type.as_deref(), &path).map(str::to_owned);
    /// Returns whether `path` plays as a video.
    fn is_workspace_video(path: String, content_type: Option<String>) -> bool => core::is_video_file(&path, content_type.as_deref());
    /// Returns the chapters sidecar path for a video recording.
    fn video_chapters_path(path: String) -> String => format!("{path}{}", core::CHAPTERS_SUFFIX);
    /// Parses unified-diff text into per-file diffs.
    fn parse_unified_diff(patch: String) -> Result<Vec<FileDiff>, CoreError>
        => core::parse_unified(&patch).map(map_vec).map_err(|e| CoreError::Decode { message: e.to_string() });
    /// Computes the diff between `before` and `after` texts.
    fn diff_workspace_texts(old_path: Option<String>, new_path: Option<String>, before: Option<String>, after: Option<String>) -> FileDiff
        => core::diff_texts(old_path.as_deref(), new_path.as_deref(), before.as_deref(), after.as_deref(), &core::DiffOptions::default()).into();
    /// Decodes a raw LZO1X or Hadoop-framed LZO Parquet page.
    fn workspace_decompress_lzo(bytes: Vec<u8>, decoded_size: u64) -> Option<Vec<u8>> => {
        let size = usize::try_from(decoded_size).ok()?;
        if size > MAX_LZO_PAGE_BYTES || bytes.is_empty() || bytes.len() > MAX_LZO_PAGE_BYTES {
            return None;
        }
        let mut decoded = vec![0; size];
        if lzokay::decompress::decompress(&bytes, &mut decoded) != Ok(size) {
            decompress_hadoop_blocks(&bytes, &mut decoded)?;
        }
        Some(decoded)
    };
}

/// A selected file or directory location scoped to one session and environment.
#[derive(Debug, uniffi::Object)]
pub struct WorkspaceBrowseLocation {
    inner: Weak<Inner>,
    generation: u64,
    session_id: String,
    environment_id: String,
    path: core::WorkspacePath,
}

impl WorkspaceBrowseLocation {
    fn sessions(&self) -> Result<Arc<Sessions>, CoreError> {
        let inner = self
            .inner
            .upgrade()
            .ok_or_else(|| CoreError::invalid_state("The workspace connection closed."))?;
        inner.check_generation(self.generation)?;
        Ok(Arc::clone(&inner.sessions))
    }

    fn file_path(&self) -> Result<core::WorkspacePath, CoreError> {
        if self.path.is_root() {
            return Err(path_error(core::PathError::Root));
        }
        Ok(self.path.clone())
    }
}

export_impl!(WorkspaceBrowseLocation {
    /// Returns the normalized path to display.
    fn display_path() -> String => |this| this.path.to_string();
    /// Reads one directory page in tree order.
    async fn list(after: Option<String>, limit: Option<u32>) -> Result<WorkspaceDirectoryPage, CoreError> => |this| {
        let mut query = core::DirectoryQuery::first_page(this.path.clone());
        query.after = after;
        if let Some(limit) = limit { query.limit = limit; }
        let mut page = this.sessions()?.list_workspace_directory(&this.session_id, &this.environment_id, query).await.map_err(workspace_error)?;
        core::sort_for_tree(&mut page.entries);
        Ok(page)
    };
    /// Reads the file and its preview.
    async fn file() -> Result<WorkspaceFile, CoreError> => |this| {
        let (sessions, path) = (this.sessions()?, this.file_path()?);
        if let Some(preview) = FilePreview::before_reading(&path) {
            return Ok(WorkspaceFile {
                path: path.as_str().to_owned(), content_type: None, byte_count: 0,
                truncated: false, preview, data_table: None,
            });
        }
        let c = sessions.read_workspace_file(&this.session_id, &this.environment_id, path).await.map_err(workspace_error)?;
        Ok(WorkspaceFile {
            data_table: core::file_data_table(&c).as_ref().map(data_table),
            preview: c.preview(&core::PreviewLimits::default()),
            path: c.path.as_str().to_owned(), content_type: c.content_type,
            byte_count: c.byte_count, truncated: c.truncated,
        })
    };
    /// Reads the file's content as raw bytes.
    async fn bytes() -> Result<WorkspaceFileBytes, CoreError> => |this| {
        let c = this.sessions()?.read_workspace_file(&this.session_id, &this.environment_id, this.file_path()?).await.map_err(workspace_error)?;
        Ok(WorkspaceFileBytes {
            path: c.path.as_str().to_owned(), content_type: c.content_type, truncated: c.truncated,
            bytes: match c.body {
                core::FileBody::Text(text) => text.into_bytes(),
                core::FileBody::Binary(bytes) => bytes,
            },
        })
    };
    /// Downloads the whole file or a byte range without the read cap.
    async fn download(offset: Option<u64>, length: Option<u64>) -> Result<WorkspaceFileDownload, CoreError> => |this| {
        let range = match (offset, length) {
            (Some(offset), Some(length)) => Some(core::ByteRange { offset, length }),
            (None, None) => None,
            _ => return Err(workspace_error(core::WorkspaceError::InvalidQuery {
                reason: "A range needs both its offset and its length.".to_owned(),
            })),
        };
        this.sessions()?.download_workspace_file(&this.session_id, &this.environment_id, this.file_path()?, range).await.map_err(workspace_error)
    };
    /// Saves `content` to this file, checking for conflicts against `base` when provided.
    async fn save(content: String, base: Option<String>) -> Result<WorkspaceSave, CoreError> => |this|
        this.sessions()?.save_workspace_file(&this.session_id, &this.environment_id, this.file_path()?, content, base.as_deref()).await.map(Into::into).map_err(workspace_error);
    /// Searches for file paths matching `query` under this location.
    async fn search(query: String, include: Vec<String>, exclude: Vec<String>, limit: Option<u32>) -> Result<WorkspacePathSearchResult, CoreError> => |this| {
        let mut search = core::PathSearchQuery::new(query);
        (search.under, search.include, search.exclude) = (this.path.clone(), include, exclude);
        if let Some(limit) = limit { search.limit = limit; }
        this.sessions()?.search_workspace_paths(&this.session_id, &this.environment_id, search).await.map_err(workspace_error)
    };
});

/// Comparison snapshot bound to a session and host commits.
#[derive(Debug, uniffi::Object)]
pub struct WorkspaceComparisonListing {
    snapshot: ComparisonSnapshot,
}

export_impl!(WorkspaceComparisonListing {
    /// Returns changed files and diff totals.
    fn changed_files() -> WorkspaceChanges => |this| changes(&this.snapshot.changes);
    /// Returns the human-readable comparison heading.
    fn comparison_title() -> String => |this| this.snapshot.title.clone();
    /// Returns whether the head is the live working copy.
    const fn working_copy_head() -> bool => |this| this.snapshot.working_copy;
});

impl ClientCore {
    fn browse_location(
        &self,
        session_id: String,
        environment_id: String,
        path: core::WorkspacePath,
    ) -> WorkspaceBrowseLocation {
        WorkspaceBrowseLocation {
            inner: Arc::downgrade(&self.inner),
            generation: lock(&self.inner.auth).generation,
            session_id,
            environment_id,
            path,
        }
    }
}

session_methods! {
    /// Reads the GitHub link for `path` in `session_id`, if available.
    fwd workspace_file_link(session_id: String = r, path: String = r) -> Option<WorkspaceFileLink>;
    /// Lists the environments of `session_id`.
    fwd workspace_environments(session_id: String = r) -> Vec<WorkspaceEnvironment> => err(workspace_error) vec;
    /// Reads one environment of `session_id`.
    fwd workspace_environment(session_id: String = r, environment_id: String = r) -> WorkspaceEnvironment
        => err(workspace_error) into;
    /// Reads the bytes of a chat preview image.
    fwd read_chat_image(session_id: String = r, environment_id: String = r, path: String = r) -> Vec<u8>
        => err(workspace_error);
    /// Lists changed files and totals for an environment.
    fwd workspace_changes(session_id: String = r, environment_id: String = r) -> WorkspaceChanges
        => err(workspace_error) into;
    /// Reads host comparison capabilities for `session_id`.
    fwd workspace_comparison_capabilities = comparison_capabilities(
        session_id: String = r,
    ) -> WorkspaceComparisonCapabilities => err(comparison_error);
    /// Lists branches, tags, or commits for comparison suggestions.
    fwd workspace_revision_suggestions = comparison_suggestions(
        session_id: String = r,
        commits: bool,
    ) -> Vec<WorkspaceRevisionSuggestion> => err(comparison_error);
}

session_methods! {
    /// Creates a browse handle for a relative or host-absolute path.
    fn workspace_browse_location(
        session_id: String,
        environment_id: String,
        path: String,
        allow_host: bool,
    ) -> Result<Arc<WorkspaceBrowseLocation>> => raw |this| {
        let selected = if path.starts_with('/') {
            if !allow_host {
                return Err(CoreError::Workspace {
                    kind: WorkspaceErrorKind::Forbidden,
                    message: "Only the session owner can browse outside its workspace.".into(),
                    requires_sign_in: false,
                });
            }
            core::WorkspacePath::host(&path)
        } else {
            core::WorkspacePath::parse(&path)
        }
        .map_err(path_error)?;
        Ok(Arc::new(this.browse_location(session_id, environment_id, selected)))
    };
    /// Reads one directory page in tree order.
    async fn list_workspace_directory(session_id: String, environment_id: String, path: String, after: Option<String>, limit: Option<u32>) -> WorkspaceDirectoryPage => raw |this|
        this.browse_location(session_id, environment_id, parse(&path)?).list(after, limit).await;
    /// Reads a workspace file and its preview.
    async fn read_workspace_file(session_id: String, environment_id: String, path: String) -> WorkspaceFile => raw |this|
        this.browse_location(session_id, environment_id, parse_file(&path)?).file().await;
    /// Reads a workspace file's raw bytes.
    async fn read_workspace_file_bytes(session_id: String, environment_id: String, path: String) -> WorkspaceFileBytes => raw |this|
        this.browse_location(session_id, environment_id, parse_file(&path)?).bytes().await;
    /// Downloads a workspace file or byte range without the read cap.
    async fn download_workspace_file(session_id: String, environment_id: String, path: String, offset: Option<u64>, length: Option<u64>) -> WorkspaceFileDownload => raw |this|
        this.browse_location(session_id, environment_id, parse_file(&path)?).download(offset, length).await;
    /// Saves `content` to `path`, checking conflicts against `base` when given.
    async fn save_workspace_file(session_id: String, environment_id: String, path: String, content: String, base: Option<String>) -> WorkspaceSave => raw |this|
        this.browse_location(session_id, environment_id, parse_file(&path)?).save(content, base).await;
    /// Searches workspace file names and paths.
    async fn search_workspace_paths(session_id: String, environment_id: String, query: PathSearchQuery) -> WorkspacePathSearchResult => raw |this|
        this.browse_location(session_id, environment_id, parse(&query.under)?).search(query.query, query.include, query.exclude, query.limit).await;
    /// Searches workspace file contents.
    async fn search_workspace_content(session_id: String, environment_id: String, query: ContentSearchQuery) -> ContentSearchResult => raw |this| {
        let mut search = core::ContentSearchQuery::new(query.query);
        (search.case_sensitive, search.regex, search.include, search.exclude) = (query.case_sensitive, query.regex, query.include, query.exclude);
        if let Some(limit) = query.limit { search.limit = limit; }
        this.sessions().search_workspace_content(&session_id, &environment_id, search).await.map(Into::into).map_err(workspace_error)
    };
    /// Computes the diff of a changed workspace file.
    async fn workspace_file_diff(session_id: String, environment_id: String, path: String) -> FileDiff => raw |this|
        this.sessions().workspace_file_diff(&session_id, &environment_id, parse_file(&path)?).await.map(|c| c.diff(&core::DiffOptions::default()).into()).map_err(workspace_error);
    /// Reads a comparison listing between `base` and `head` (or the default branch point).
    async fn workspace_comparison_listing(session_id: String, base: Option<String>, head: String) -> Arc<WorkspaceComparisonListing> => raw |this| {
        let snapshot = this.sessions().workspace_comparison(&session_id, base.as_deref().map(|b| (b, head.as_str()))).await.map_err(comparison_error)?;
        Ok(Arc::new(WorkspaceComparisonListing { snapshot }))
    };
    /// Computes the file diff within a comparison snapshot.
    async fn workspace_comparison_diff(session_id: String, listing: Arc<WorkspaceComparisonListing>, path: String) -> FileDiff => raw |this|
        this.sessions().comparison_file(&session_id, &listing.snapshot, &path).await.map(|c| c.diff(&core::DiffOptions::default()).into()).map_err(comparison_error);
}
