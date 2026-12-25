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
    enum_from, export_fns, export_impl, ffi_enums, ffi_records, map_struct, map_vec,
    session_methods, struct_from, u64_of, usize_of,
};
use crate::runtime::Sessions;

const MAX_LZO_PAGE_BYTES: usize = 64 * 1024 * 1024;

ffi_enums! {
    [Clone, Copy, PartialEq, Eq, Hash]
    pub enum WorkspaceErrorKind {
        NotConnected, InvalidInput, NotFound, NotChanged, Unavailable, Forbidden,
        RunnerOffline, SearchDisabled, SearchFailed, Server,
    }
    pub enum WorkspaceSave { Saved { created: bool }, Conflict { latest: Option<String> } }
}

ffi_records! {
    pub struct WorkspaceChanges {
        files: Vec<WorkspaceChangedFile>, totals: WorkspaceChangeTotals, has_more: bool,
    }
    pub struct WorkspaceEnvironment {
        id: String, name: Option<String>, role: Option<String>, environment_type: Option<String>,
        root: Option<String>, home: Option<String>, unconfined: Option<bool>, is_primary: bool,
    }
    pub struct WorkspaceFile {
        path: String, content_type: Option<String>, byte_count: u64, truncated: bool,
        preview: FilePreview, ?data_table: Option<WorkspaceDataTable>,
    }
    pub struct WorkspaceDataColumn {
        name: String, column_type: WorkspaceDataColumnType, ranks: Vec<u32>,
    }
    pub struct WorkspaceDataTable {
        columns: Vec<WorkspaceDataColumn>, rows: Vec<Vec<String>>, total_rows: u64,
        total_columns: u64, encoding: String, ?description: String, ?text_cut: bool, truncated: bool,
    }
    pub struct WorkspaceFileBytes {
        path: String, content_type: Option<String>, truncated: bool, bytes: Vec<u8>,
    }
    pub struct ContentSearchResult {
        files: Vec<ContentSearchFile>, truncated: bool, warning: Option<String>,
    }
    pub struct ContentSearchQuery {
        query: String, ?case_sensitive: bool, ?regex: bool, ?include: Vec<String>,
        ?exclude: Vec<String>, ?limit: Option<u32>,
    }
    pub struct DiffHunk {
        old_start: u64, old_count: u64, new_start: u64, new_count: u64,
        section: String, header: String, lines: Vec<DiffLine>,
    }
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
    CoreError::Workspace {
        kind,
        requires_sign_in: matches!(&error, E::Session(s) if s.requires_sign_in()),
        message: error.to_string(),
    }
}

fn comparison_error(error: omnigent_core::SessionError) -> CoreError {
    workspace_error(error.into())
}

fn path_error(error: core::PathError) -> CoreError {
    workspace_error(core::WorkspaceError::InvalidPath(error))
}

fn data_table(table: &core::DataTable) -> WorkspaceDataTable {
    WorkspaceDataTable {
        columns: table
            .header
            .iter()
            .zip(&table.column_types)
            .enumerate()
            .map(|(i, (name, column_type))| WorkspaceDataColumn {
                name: name.clone(),
                column_type: *column_type,
                ranks: table.column_ranks(i),
            })
            .collect(),
        rows: table.rows.clone(),
        total_rows: u64_of(table.total_rows),
        total_columns: u64_of(table.total_columns),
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
            vars: [display_path, is_identical, split_rows],
            set: {
                added: stats.added, removed: stats.removed,
                hunks: diff.hunks.into_iter().map(|hunk| {
                    let header = hunk.header();
                    map_struct!(hunk => DiffHunk {
                        same: [old_start, old_count, new_start, new_count, section, lines],
                        vars: [header],
                    })
                }).collect(),
            },
        })
    }
}

struct_from!(core::WorkspaceEnvironment => WorkspaceEnvironment {
    same: [id, name, role, environment_type, root, home, unconfined],
    pre(env): { is_primary: env.is_primary() },
});
impl From<core::ChangesList> for WorkspaceChanges {
    fn from(list: core::ChangesList) -> Self {
        changes(&list)
    }
}
struct_from!(core::ContentSearchResult => ContentSearchResult {
    same: [truncated, warning], pre(r): { files: r.files() },
});
enum_from!(core::FileSave => WorkspaceSave {
    S::Saved(written) => Self::Saved { created: written.created },
    S::Conflict { latest } => Self::Conflict { latest },
});

fn take_lzo_len(input: &mut &[u8]) -> Option<usize> {
    let (bytes, rest) = input.split_first_chunk::<4>()?;
    *input = rest;
    usize::try_from(u32::from_be_bytes(*bytes)).ok()
}

fn decompress_hadoop_blocks(mut input: &[u8], mut output: &mut [u8]) -> Option<()> {
    while !input.is_empty() {
        let mut block = output.split_off_mut(..take_lzo_len(&mut input)?)?;
        if block.is_empty() {
            return (input.is_empty() && output.is_empty()).then_some(());
        }
        while !block.is_empty() {
            let len = take_lzo_len(&mut input)?;
            let compressed = input.split_off(..len)?;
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
    fn workspace_data_table(text: String, path: String) -> Option<WorkspaceDataTable> =>
        core::parse_data_table(text.strip_prefix('\u{feff}').unwrap_or(&text), &path, "utf-8").map(|t| data_table(&t));
    fn workspace_data_table_from_records(
        records: Vec<Vec<String>>, total_rows: u64, total_columns: u64, description: String, text_cut: bool,
    ) -> Option<WorkspaceDataTable> =>
        core::table_from_records(records, usize_of(total_rows), usize_of(total_columns), &description, text_cut)
            .map(|t| data_table(&t));
    fn absolute_location(root: String, path: String) -> Result<String, CoreError> =>
        Ok(core::absolute_location(&root, &core::WorkspacePath::parse(&path).map_err(path_error)?));
    fn workspace_video_type(content_type: Option<String>, path: String) -> Option<String>
        => core::allowed_video_type(content_type.as_deref(), &path).map(str::to_owned);
    fn video_chapters_path(path: String) -> String => format!("{path}{}", core::CHAPTERS_SUFFIX);
    fn parse_unified_diff(patch: String) -> Result<Vec<FileDiff>, CoreError>
        => core::parse_unified(&patch).map(map_vec).map_err(|e| CoreError::Decode { message: e.to_string() });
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
    fn display_path() -> String => |this| this.path.to_string();
    async fn list(after: Option<String>, limit: Option<u32>) -> Result<WorkspaceDirectoryPage, CoreError> => |this| {
        let mut query = core::DirectoryQuery::first_page(this.path.clone());
        query.after = after;
        if let Some(limit) = limit { query.limit = limit; }
        let mut page = this.sessions()?.list_workspace_directory(&this.session_id, &this.environment_id, query).await.map_err(workspace_error)?;
        core::sort_for_tree(&mut page.entries);
        Ok(page)
    };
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
    async fn save(content: String, base: Option<String>) -> Result<WorkspaceSave, CoreError> => |this|
        this.sessions()?.save_workspace_file(&this.session_id, &this.environment_id, this.file_path()?, content, base.as_deref()).await.map(Into::into).map_err(workspace_error);
    async fn search(query: String, include: Vec<String>, exclude: Vec<String>, limit: Option<u32>) -> Result<WorkspacePathSearchResult, CoreError> => |this| {
        let mut search = core::PathSearchQuery::new(query);
        (search.under, search.include, search.exclude) = (this.path.clone(), include, exclude);
        if let Some(limit) = limit { search.limit = limit; }
        this.sessions()?.search_workspace_paths(&this.session_id, &this.environment_id, search).await.map_err(workspace_error)
    };
});

#[derive(Debug, uniffi::Object)]
pub struct WorkspaceComparisonListing {
    snapshot: ComparisonSnapshot,
}

export_impl!(WorkspaceComparisonListing {
    fn changed_files() -> WorkspaceChanges => |this| changes(&this.snapshot.changes);
    fn comparison_title() -> String => |this| this.snapshot.title.clone();
    const fn working_copy_head() -> bool => |this| this.snapshot.working_copy;
});

session_methods! {
    fwd workspace_file_link(session_id: String = r, path: String = r) -> Option<WorkspaceFileLink>;
    fwd workspace_environment(session_id: String = r, environment_id: String = r) -> WorkspaceEnvironment
        => err(workspace_error) into;
    fwd read_chat_image(session_id: String = r, environment_id: String = r, path: String = r) -> Vec<u8>
        => err(workspace_error);
    fwd workspace_changes(session_id: String = r, environment_id: String = r) -> WorkspaceChanges
        => err(workspace_error) into;
    fwd workspace_comparison_capabilities = comparison_capabilities(session_id: String = r) -> WorkspaceComparisonCapabilities
        => err(comparison_error);
    fwd workspace_revision_suggestions = comparison_suggestions(session_id: String = r, commits: bool) -> Vec<WorkspaceRevisionSuggestion>
        => err(comparison_error);
    fn workspace_browse_location(
        session_id: String, environment_id: String, path: String, allow_host: bool,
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
        }.map_err(path_error)?;
        Ok(Arc::new(WorkspaceBrowseLocation {
            inner: Arc::downgrade(&this.inner),
            generation: lock(&this.inner.auth).generation,
            session_id, environment_id, path: selected,
        }))
    };
    async fn search_workspace_content(session_id: String, environment_id: String, query: ContentSearchQuery) -> ContentSearchResult => raw |this| {
        let mut search = core::ContentSearchQuery::new(query.query);
        (search.case_sensitive, search.regex, search.include, search.exclude) = (query.case_sensitive, query.regex, query.include, query.exclude);
        if let Some(limit) = query.limit { search.limit = limit; }
        this.sessions().search_workspace_content(&session_id, &environment_id, search).await.map(Into::into).map_err(workspace_error)
    };
    async fn workspace_file_diff(session_id: String, environment_id: String, path: String) -> FileDiff => raw |this|
        this.sessions().workspace_file_diff(&session_id, &environment_id, core::WorkspacePath::parse_file(&path).map_err(path_error)?)
            .await.map(|c| c.diff(&core::DiffOptions::default()).into()).map_err(workspace_error);
    async fn workspace_comparison_listing(session_id: String, base: Option<String>, head: String) -> Arc<WorkspaceComparisonListing> => raw |this| {
        let snapshot = this.sessions().workspace_comparison(&session_id, base.as_deref().map(|b| (b, head.as_str()))).await.map_err(comparison_error)?;
        Ok(Arc::new(WorkspaceComparisonListing { snapshot }))
    };
    async fn workspace_comparison_diff(session_id: String, listing: Arc<WorkspaceComparisonListing>, path: String) -> FileDiff => raw |this|
        this.sessions().comparison_file(&session_id, &listing.snapshot, &path).await
            .map(|c| c.diff(&core::DiffOptions::default()).into()).map_err(comparison_error);
}
