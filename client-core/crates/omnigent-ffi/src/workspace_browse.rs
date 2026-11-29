//! Host-authorized file browsing with the same file decoding and write conflict checks as the workspace.
use std::sync::{Arc, Weak};

use crate::client::Inner;
use crate::engine::lock;

use super::{
    ClientCore, CoreError, WorkspaceDirectoryPage, WorkspaceFile, WorkspaceFileBytes,
    WorkspaceFileDownload, WorkspacePathSearchResult, WorkspaceSave, core, data_table, entry,
    path_error, preview, workspace_error,
};
use crate::runtime::Sessions;

/// A selected location in one session and environment. Its base is preserved across reads and writes.
#[derive(Debug, uniffi::Object)]
pub struct WorkspaceBrowseLocation {
    inner: Weak<Inner>,
    generation: u64,
    session_id: String,
    environment_id: String,
    path: core::WorkspacePath,
}

impl ClientCore {
    pub(super) fn browse_location(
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

#[uniffi::export]
impl ClientCore {
    /// A file or folder selected in the native Files panel. The server enforces the owner's reach.
    ///
    /// # Errors
    /// An absolute location requires host browsing. Traversal and invalid paths are refused.
    pub fn workspace_browse_location(
        &self,
        session_id: String,
        environment_id: String,
        path: String,
        allow_host: bool,
    ) -> Result<Arc<WorkspaceBrowseLocation>, CoreError> {
        let selected = if path.starts_with('/') {
            if !allow_host {
                return Err(CoreError::Workspace {
                    kind: super::WorkspaceErrorKind::Forbidden,
                    message: "Only the session owner can browse outside its workspace.".into(),
                    requires_sign_in: false,
                });
            }
            core::WorkspacePath::host(&path)
        } else {
            core::WorkspacePath::parse(&path)
        }
        .map_err(path_error)?;
        Ok(Arc::new(self.browse_location(
            session_id,
            environment_id,
            selected,
        )))
    }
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

#[uniffi::export]
impl WorkspaceBrowseLocation {
    /// The normalized path to show to the viewer.
    #[must_use]
    pub fn display_path(&self) -> String {
        self.path.to_string()
    }
    /// One page of the directory `path` (`""` for the root), in tree order. `after` is the
    /// previous page's `next_cursor`; `limit` defaults to the server maximum.
    ///
    /// # Errors
    ///
    /// [`CoreError::Workspace`]; kind `Server` when `path` is a file.
    pub async fn list(
        &self,
        after: Option<String>,
        limit: Option<u32>,
    ) -> Result<WorkspaceDirectoryPage, CoreError> {
        let mut query = core::DirectoryQuery::first_page(self.path.clone());
        query.after = after;
        if let Some(limit) = limit {
            query.limit = limit;
        }
        let page = self
            .sessions()?
            .list_workspace_directory(&self.session_id, &self.environment_id, query)
            .await
            .map_err(workspace_error)?;
        let mut entries = page.entries;
        core::sort_for_tree(&mut entries);
        Ok(WorkspaceDirectoryPage {
            directory: page.directory.as_str().to_owned(),
            entries: entries.into_iter().map(entry).collect(),
            next_cursor: page.next_cursor,
        })
    }
    /// The file `path` and its preview (text with its facts, an image, or why it is binary).
    ///
    /// # Errors
    ///
    /// [`CoreError::Workspace`]; kind `InvalidInput` for the root, `Server` for a directory.
    pub async fn file(&self) -> Result<WorkspaceFile, CoreError> {
        let sessions = self.sessions()?;
        let path = self.file_path()?;
        // A video by its name is never read through the capped envelope; the player streams it.
        if let Some(shown) = core::FilePreview::before_reading(&path) {
            return Ok(WorkspaceFile {
                path: path.as_str().to_owned(),
                content_type: None,
                byte_count: 0,
                truncated: false,
                preview: preview(shown),
                data_table: None,
            });
        }
        let content = sessions
            .read_workspace_file(&self.session_id, &self.environment_id, path)
            .await
            .map_err(workspace_error)?;
        Ok(WorkspaceFile {
            data_table: core::file_data_table(&content).as_ref().map(data_table),
            preview: preview(content.preview(&core::PreviewLimits::default())),
            path: content.path.as_str().to_owned(),
            content_type: content.content_type,
            byte_count: content.byte_count,
            truncated: content.truncated,
        })
    }
    /// The file `path`'s content as bytes, for sharing it or opening it in another app.
    ///
    /// # Errors
    ///
    /// [`CoreError::Workspace`]; kind `InvalidInput` for the root, `Server` for a directory.
    pub async fn bytes(&self) -> Result<WorkspaceFileBytes, CoreError> {
        let content = self
            .sessions()?
            .read_workspace_file(&self.session_id, &self.environment_id, self.file_path()?)
            .await
            .map_err(workspace_error)?;
        Ok(WorkspaceFileBytes {
            path: content.path.as_str().to_owned(),
            content_type: content.content_type,
            truncated: content.truncated,
            bytes: match content.body {
                core::FileBody::Text(text) => text.into_bytes(),
                core::FileBody::Binary(bytes) => bytes,
            },
        })
    }
    /// The file `path`'s raw bytes without the read cap: the whole file, or `length` bytes from
    /// `offset` when both are given (a video's ranged reads).
    ///
    /// # Errors
    ///
    /// [`CoreError::Workspace`]; kind `InvalidInput` for the root, an empty range or one past the
    /// end, `RunnerOffline` when the runner cannot serve downloads.
    pub async fn download(
        &self,
        offset: Option<u64>,
        length: Option<u64>,
    ) -> Result<WorkspaceFileDownload, CoreError> {
        let range = match (offset, length) {
            (Some(offset), Some(length)) => Some(core::ByteRange { offset, length }),
            (None, None) => None,
            _ => {
                return Err(workspace_error(core::WorkspaceError::InvalidQuery {
                    reason: "A range needs both its offset and its length.".to_owned(),
                }));
            }
        };
        let download = self
            .sessions()?
            .download_workspace_file(
                &self.session_id,
                &self.environment_id,
                self.file_path()?,
                range,
            )
            .await
            .map_err(workspace_error)?;
        Ok(WorkspaceFileDownload {
            path: download.path.as_str().to_owned(),
            content_type: download.content_type,
            offset: download.offset,
            total_length: download.total_length,
            bytes: download.bytes,
        })
    }
    /// Saves `content` as the file `path`. With `base` (the text the edit started from), the
    /// file is read first and a change by someone else since is returned as a conflict, with
    /// nothing written; without it the file is overwritten.
    ///
    /// # Errors
    ///
    /// [`CoreError::Workspace`]; kind `Forbidden` without edit access.
    pub async fn save(
        &self,
        content: String,
        base: Option<String>,
    ) -> Result<WorkspaceSave, CoreError> {
        self.sessions()?
            .save_workspace_file(
                &self.session_id,
                &self.environment_id,
                self.file_path()?,
                content,
                base.as_deref(),
            )
            .await
            .map(Into::into)
            .map_err(workspace_error)
    }
    /// Files whose name or path contains the query.
    ///
    /// # Errors
    ///
    /// [`CoreError::Workspace`].
    pub async fn search(
        &self,
        query: String,
        include: Vec<String>,
        exclude: Vec<String>,
        limit: Option<u32>,
    ) -> Result<WorkspacePathSearchResult, CoreError> {
        let mut search = core::PathSearchQuery::new(query);
        search.under = self.path.clone();
        search.include = include;
        search.exclude = exclude;
        if let Some(limit) = limit {
            search.limit = limit;
        }
        let result = self
            .sessions()?
            .search_workspace_paths(&self.session_id, &self.environment_id, search)
            .await
            .map_err(workspace_error)?;
        Ok(WorkspacePathSearchResult {
            directory: result.directory.as_str().to_owned(),
            entries: result.entries.into_iter().map(entry).collect(),
            has_more: result.has_more,
            truncated: result.truncated,
        })
    }
}
