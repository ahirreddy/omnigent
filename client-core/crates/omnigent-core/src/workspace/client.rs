//! Workspace reads on [`ClientCore`].

use super::download::{ByteRange, FileDownload};
use super::error::WorkspaceError;
use super::model::{ChangesList, DirectoryPage, PathSearchResult, WorkspaceEnvironment};
use super::path::WorkspacePath;
use super::request::{
    DirectoryQuery, FileDownloadQuery, WorkspaceOperation, WorkspaceRequest, WorkspaceResponse,
    with_segments,
};
use super::search::PathSearchQuery;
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
        let prepared = self.prepare(route.method, &route.path, &route.query, None)?;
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
        "One environment, including its absolute root when reported." workspace_environment(session_id: &str, environment_id: &str) -> WorkspaceEnvironment => (session_id, environment_id, WorkspaceOperation::GetEnvironment) => Environment;
        "One page of a directory." list_workspace_directory(session_id: &str, environment_id: &str, query: DirectoryQuery) -> DirectoryPage => (session_id, environment_id, WorkspaceOperation::ListDirectory(query)) => Directory;
        "A file's raw bytes without the read cap, or `range`." download_workspace_file(session_id: &str, environment_id: &str, path: WorkspacePath, range: Option<ByteRange>) -> FileDownload => (session_id, environment_id, WorkspaceOperation::DownloadFile(build! { FileDownloadQuery { path, range } })) => Download;
        "Files whose name or path contains the query." search_workspace_paths(session_id: &str, environment_id: &str, query: PathSearchQuery) -> PathSearchResult => (session_id, environment_id, WorkspaceOperation::SearchPaths(query)) => PathSearch;
        "Every file changed this session." workspace_changes(session_id: &str, environment_id: &str) -> ChangesList => (session_id, environment_id, WorkspaceOperation::ListChanges) => Changes;
    }
}

#[cfg(test)]
mod reply_kind_tests {
    use super::*;

    #[test]
    fn a_reply_for_an_operation_of_another_kind_is_malformed() {
        assert!(matches!(
            unexpected(&WorkspaceResponse::Changes(ChangesList {
                entries: Vec::new(),
                has_more: false,
            })),
            WorkspaceError::MalformedResponse { .. }
        ));
    }
}
