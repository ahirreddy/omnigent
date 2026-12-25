//! Workspace reads on [`ClientCore`].

use super::content::{FileBody, FileContent};
use super::download::{ByteRange, FileDownload};
use super::error::WorkspaceError;
use super::model::{
    ChangesList, DirectoryPage, FileDiffContent, FileSave, FileWritten, PathSearchResult,
    SessionFilesPage, WorkspaceEnvironment,
};
use super::path::WorkspacePath;
use super::request::{
    DirectoryQuery, FileDownloadQuery, FileWrite, SessionFilesQuery, WorkspaceOperation,
    WorkspaceRequest, WorkspaceResponse, with_segments,
};
use super::search::{ContentSearchQuery, ContentSearchResult, PathSearchQuery};
use crate::client::{ClientCore, SessionError};
use crate::http::{HttpTransport, TransportError};
use crate::macros::{build, lut};

fn unexpected(response: &WorkspaceResponse) -> WorkspaceError {
    WorkspaceError::malformed("workspace", format!("unexpected response {response:?}"))
}

macro_rules! workspace_ops {
    ($( $doc:literal $name:ident ($($arg:ident : $ty:ty),*) -> $ret:ty => ($sid:expr, $env:expr, $op:expr) => $var:ident; )+) => {
        $(
            #[doc = $doc]
            /// # Errors
            /// See [`ClientCore::workspace`].
            #[allow(clippy::future_not_send, reason = "Send-ness follows the host transport")]
            pub async fn $name(&self, $($arg: $ty),*) -> Result<$ret, WorkspaceError> {
                let request = WorkspaceRequest::new($sid, $env, $op)?;
                match self.workspace(&request).await? {
                    WorkspaceResponse::$var(value) => Ok(value),
                    other => Err(unexpected(&other)),
                }
            }
        )+
    };
}

impl<T: HttpTransport> ClientCore<T> {
    /// Sends `request` on the current connection and decodes the answer.
    /// # Errors
    /// See [`WorkspaceError`].
    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    pub async fn workspace(
        &self,
        request: &WorkspaceRequest,
    ) -> Result<WorkspaceResponse, WorkspaceError> {
        let route = request.route()?;
        let prepared =
            self.prepare(route.method, &route.path, &route.query, route.body.as_ref())?;
        let http = with_segments(route.with_headers(prepared.request), &route.segments)?;
        let identity = self.connected_server();
        let response = self.send_routed(http, prepared.addressing).await.map_err(|e| {
            lut! { e; TransportError::Cancelled => SessionError::Cancelled; other => SessionError::Transport(other); }
        })?;
        if !self.is_connected() || self.connected_server() != identity {
            return Err(SessionError::NotConnected.into());
        }
        let decoded = request.decode(&response);
        if decoded.as_ref().is_err_and(WorkspaceError::ends_connection) {
            self.disconnect();
        }
        decoded
    }

    workspace_ops! {
        "The session's environments." workspace_environments(session_id: &str) -> Vec<WorkspaceEnvironment> => (session_id, super::DEFAULT_ENVIRONMENT_ID, WorkspaceOperation::ListEnvironments) => Environments;
        "One environment, including its absolute root when reported." workspace_environment(session_id: &str, environment_id: &str) -> WorkspaceEnvironment => (session_id, environment_id, WorkspaceOperation::GetEnvironment) => Environment;
        "One page of a directory." list_workspace_directory(session_id: &str, environment_id: &str, query: DirectoryQuery) -> DirectoryPage => (session_id, environment_id, WorkspaceOperation::ListDirectory(query)) => Directory;
        "A file's content (capped at 10 MiB)." read_workspace_file(session_id: &str, environment_id: &str, path: WorkspacePath) -> FileContent => (session_id, environment_id, WorkspaceOperation::ReadFile(path)) => File;
        "A file's raw bytes without the read cap, or `range`." download_workspace_file(session_id: &str, environment_id: &str, path: WorkspacePath, range: Option<ByteRange>) -> FileDownload => (session_id, environment_id, WorkspaceOperation::DownloadFile(build! { FileDownloadQuery { path, range } })) => Download;
        "Replaces the file's content with `content`." write_workspace_file(session_id: &str, environment_id: &str, path: WorkspacePath, content: String) -> FileWritten => (session_id, environment_id, WorkspaceOperation::WriteFile(build! { FileWrite { path, content } })) => Written;
        "Files whose name or path contains the query." search_workspace_paths(session_id: &str, environment_id: &str, query: PathSearchQuery) -> PathSearchResult => (session_id, environment_id, WorkspaceOperation::SearchPaths(query)) => PathSearch;
        "Lines whose text matches the query." search_workspace_content(session_id: &str, environment_id: &str, query: ContentSearchQuery) -> ContentSearchResult => (session_id, environment_id, WorkspaceOperation::SearchContent(query)) => ContentSearch;
        "Every file changed this session." workspace_changes(session_id: &str, environment_id: &str) -> ChangesList => (session_id, environment_id, WorkspaceOperation::ListChanges) => Changes;
        "A changed file's before and after text." workspace_file_diff(session_id: &str, environment_id: &str, path: WorkspacePath) -> FileDiffContent => (session_id, environment_id, WorkspaceOperation::FileDiff(path)) => FileDiff;
        "One page of files uploaded to the session." session_files(session_id: &str, query: SessionFilesQuery) -> SessionFilesPage => (session_id, super::DEFAULT_ENVIRONMENT_ID, WorkspaceOperation::ListSessionFiles(query)) => SessionFiles;
    }

    /// Saves an edit of a file read as `base`, checking for concurrent edits first.
    /// # Errors
    /// See [`ClientCore::read_workspace_file`] and [`ClientCore::write_workspace_file`].
    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport"
    )]
    pub async fn save_workspace_file(
        &self,
        session_id: &str,
        environment_id: &str,
        path: WorkspacePath,
        content: String,
        base: Option<&str>,
    ) -> Result<FileSave, WorkspaceError> {
        if let Some(base) = base {
            let latest = lut! { self.read_workspace_file(session_id, environment_id, path.clone()).await;
                Ok(FileContent { body: FileBody::Text(text), truncated: false, .. }) => Some(text);
                Ok(_) | Err(WorkspaceError::NotFound { .. }) => None;
                Err(error) => return Err(error);
            };
            if latest.as_deref() != Some(base) && latest.as_deref() != Some(content.as_str()) {
                return Ok(FileSave::Conflict { latest });
            }
        }
        self.write_workspace_file(session_id, environment_id, path, content)
            .await
            .map(FileSave::Saved)
    }
}

#[cfg(test)]
mod reply_kind_tests {
    use super::*;
    #[test]
    fn a_reply_for_an_operation_of_another_kind_is_malformed() {
        assert!(matches!(
            unexpected(&WorkspaceResponse::Environments(Vec::new())),
            WorkspaceError::MalformedResponse { .. }
        ));
    }
}
