//! Session workspace files, host browsing, and environment reads.

use std::sync::{Arc, Weak};

use omnigent_core::workspace as core;
pub use omnigent_core::workspace::{
    ChangeStatus as WorkspaceChangeStatus, ChangeTotals as WorkspaceChangeTotals,
    ChangedFileEntry as WorkspaceChangedFile, DirectoryPage as WorkspaceDirectoryPage,
    EntryKind as WorkspaceEntryKind, FileDownload as WorkspaceFileDownload,
    PathSearchResult as WorkspacePathSearchResult, SyntaxLanguage, WorkspaceEntry,
};

use crate::client::{ClientCore, Inner};
use crate::engine::lock;
use crate::errors::CoreError;
use crate::macros::{
    export_fns, export_impl, ffi_enums, ffi_records, fns, impl_fns, session_methods, struct_from,
};
use crate::runtime::Sessions;

ffi_enums! {
    [Clone, Copy, PartialEq, Eq, Hash] pub enum WorkspaceErrorKind {
        NotConnected, InvalidInput, NotFound, NotChanged, Unavailable, Forbidden,
        RunnerOffline, SearchDisabled, SearchFailed, Server,
    }
}
ffi_records! {
    pub struct WorkspaceChanges { files: Vec<WorkspaceChangedFile>, totals: WorkspaceChangeTotals, has_more: bool }
    pub struct WorkspaceEnvironment {
        id: String, name: Option<String>, role: Option<String>, environment_type: Option<String>,
        root: Option<String>, home: Option<String>, unconfined: Option<bool>, is_primary: bool,
    }
}
fns! {
    pub(crate) fn workspace_error(error: core::WorkspaceError) -> CoreError => {
        use {WorkspaceErrorKind as K, core::WorkspaceError as E, omnigent_core::SessionError as S};
        let kind = match &error {
            E::InvalidPath(_) | E::InvalidIdentifier { .. } | E::InvalidQuery { .. } | E::Rejected { .. } | E::Session(S::InvalidIdentifier { .. }) => K::InvalidInput,
            E::Session(S::NotConnected | S::Unauthorized { .. } | S::Transport(_) | S::Cancelled) => K::NotConnected,
            E::Session(S::Forbidden) | E::Forbidden { .. } | E::PathUnreachable { .. } => K::Forbidden,
            E::Session(S::SessionNotFound { .. }) | E::Unavailable { .. } | E::ChangesUnavailable { .. } => K::Unavailable,
            E::NotFound { .. } => K::NotFound,
            E::NotChanged { .. } => K::NotChanged,
            E::ContentSearchDisabled => K::SearchDisabled,
            E::SearchFailed { .. } => K::SearchFailed,
            E::RunnerOffline { .. } => K::RunnerOffline,
            E::Session(_) | E::Server { .. } | E::UnexpectedKind { .. } | E::MalformedResponse { .. } => K::Server,
        };
        CoreError::Workspace { kind, requires_sign_in: matches!(&error, E::Session(s) if s.requires_sign_in()), message: error.to_string() }
    };
    fn path_error(error: core::PathError) -> CoreError => workspace_error(core::WorkspaceError::InvalidPath(error));
    fn changes(list: &core::ChangesList) -> WorkspaceChanges =>
        WorkspaceChanges { files: list.sorted_by_path(), totals: list.totals(), has_more: list.has_more };
}
struct_from! {
    core::WorkspaceEnvironment => WorkspaceEnvironment { same: [id, name, role, environment_type, root, home, unconfined], pre(env): { is_primary: env.is_primary() } };
}
impl From<core::ChangesList> for WorkspaceChanges {
    fn from(list: core::ChangesList) -> Self {
        changes(&list)
    }
}
export_fns! {
    fn workspace_video_type(content_type: Option<String>, path: String) -> Option<String> =>
        core::allowed_video_type(content_type.as_deref(), &path).map(str::to_owned);
}
#[derive(Debug, uniffi::Object)]
pub struct WorkspaceBrowseLocation {
    inner: Weak<Inner>,
    generation: u64,
    session_id: String,
    environment_id: String,
    path: core::WorkspacePath,
}
impl_fns! {
    WorkspaceBrowseLocation {
        fn sessions(&self) -> Result<Arc<Sessions>, CoreError> => {
            let inner = self.inner.upgrade().ok_or_else(|| CoreError::invalid_state("The workspace connection closed."))?;
            inner.check_generation(self.generation)?;
            Ok(Arc::clone(&inner.sessions))
        };
        fn file_path(&self) -> Result<core::WorkspacePath, CoreError> =>
            if self.path.is_root() { Err(path_error(core::PathError::Root)) } else { Ok(self.path.clone()) };
    }
}
export_impl! { WorkspaceBrowseLocation {
    async fn list(after: Option<String>, limit: Option<u32>) -> Result<WorkspaceDirectoryPage, CoreError> => |this| {
        let mut query = core::DirectoryQuery::first_page(this.path.clone());
        query.after = after;
        if let Some(limit) = limit { query.limit = limit; }
        let mut page = this.sessions()?.list_workspace_directory(&this.session_id, &this.environment_id, query).await.map_err(workspace_error)?;
        core::sort_for_tree(&mut page.entries);
        Ok(page)
    };
    async fn download(offset: Option<u64>, length: Option<u64>) -> Result<WorkspaceFileDownload, CoreError> => |this| {
        let range = match (offset, length) {
            (Some(offset), Some(length)) => Some(core::ByteRange { offset, length }),
            (None, None) => None,
            _ => return Err(workspace_error(core::WorkspaceError::InvalidQuery { reason: "A range needs both its offset and its length.".to_owned() })),
        };
        this.sessions()?.download_workspace_file(&this.session_id, &this.environment_id, this.file_path()?, range).await.map_err(workspace_error)
    };
    async fn search(query: String, include: Vec<String>, exclude: Vec<String>, limit: Option<u32>) -> Result<WorkspacePathSearchResult, CoreError> => |this| {
        let mut search = core::PathSearchQuery::new(query);
        (search.under, search.include, search.exclude) = (this.path.clone(), include, exclude);
        if let Some(limit) = limit { search.limit = limit; }
        this.sessions()?.search_workspace_paths(&this.session_id, &this.environment_id, search).await.map_err(workspace_error)
    };
} }
session_methods! {
    fwd workspace_environment(session_id: String = r, environment_id: String = r) -> WorkspaceEnvironment => err(workspace_error) into;
    fwd read_chat_image(session_id: String = r, environment_id: String = r, path: String = r) -> Vec<u8> => err(workspace_error);
    fwd workspace_changes(session_id: String = r, environment_id: String = r) -> WorkspaceChanges => err(workspace_error) into;
    fn workspace_browse_location(session_id: String, environment_id: String, path: String, allow_host: bool) -> Result<Arc<WorkspaceBrowseLocation>> => raw |this| {
        let selected = if path.starts_with('/') {
            if !allow_host {
                return Err(CoreError::Workspace { kind: WorkspaceErrorKind::Forbidden, message: "Only the session owner can browse outside its workspace.".into(), requires_sign_in: false });
            }
            core::WorkspacePath::host(&path)
        } else { core::WorkspacePath::parse(&path) }.map_err(path_error)?;
        Ok(Arc::new(WorkspaceBrowseLocation { inner: Arc::downgrade(&this.inner), generation: lock(&this.inner.auth).generation, session_id, environment_id, path: selected }))
    };
}
