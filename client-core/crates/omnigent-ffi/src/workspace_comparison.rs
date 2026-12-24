//! The workspace host's comparison chooser and immutable file snapshots.
use std::sync::Arc;

use omnigent_core::workspace::DiffOptions;
use omnigent_core::workspace_comparison::ComparisonSnapshot;
pub use omnigent_core::workspace_comparison::{
    ComparisonCapabilities as WorkspaceComparisonCapabilities,
    RevisionSources as WorkspaceRevisionSources, RevisionSuggestion as WorkspaceRevisionSuggestion,
};

use crate::client::ClientCore;
use crate::errors::CoreError;
use crate::workspace::{FileDiff, WorkspaceChanges, changes, workspace_error};

fn failure(error: omnigent_core::SessionError) -> CoreError {
    workspace_error(error.into())
}

/// Comparison listing bound to the session and the commits reported by its host.
#[derive(Debug, uniffi::Object)]
pub struct WorkspaceComparisonListing {
    snapshot: ComparisonSnapshot,
}

#[uniffi::export]
impl WorkspaceComparisonListing {
    /// Changed files and totals.
    pub fn changed_files(&self) -> WorkspaceChanges {
        changes(&self.snapshot.changes)
    }
    /// Human-readable comparison heading.
    pub fn comparison_title(&self) -> String {
        self.snapshot.title.clone()
    }
    /// Whether the head is the actual workspace.
    pub const fn working_copy_head(&self) -> bool {
        self.snapshot.working_copy
    }
}

#[uniffi::export]
impl ClientCore {
    /// Read the host's comparison methods, gated on server support.
    ///
    /// # Errors
    /// Returns a connection, access or host error.
    pub async fn workspace_comparison_capabilities(
        &self,
        session_id: String,
    ) -> Result<WorkspaceComparisonCapabilities, CoreError> {
        self.sessions()
            .comparison_capabilities(&session_id)
            .await
            .map_err(failure)
    }
    /// An explicit base and head (empty for the working copy), or the default branch point.
    ///
    /// # Errors
    /// Returns the host's reason the comparison cannot be made.
    pub async fn workspace_comparison_listing(
        &self,
        session_id: String,
        base: Option<String>,
        head: String,
    ) -> Result<Arc<WorkspaceComparisonListing>, CoreError> {
        let snapshot = self
            .sessions()
            .workspace_comparison(&session_id, base.as_deref().map(|b| (b, head.as_str())))
            .await
            .map_err(failure)?;
        Ok(Arc::new(WorkspaceComparisonListing { snapshot }))
    }
    /// Branches/tags or commits for this session's repository.
    ///
    /// # Errors
    /// Returns a connection, access or host error.
    pub async fn workspace_revision_suggestions(
        &self,
        session_id: String,
        commits: bool,
    ) -> Result<Vec<WorkspaceRevisionSuggestion>, CoreError> {
        self.sessions()
            .comparison_suggestions(&session_id, commits)
            .await
            .map_err(failure)
    }
    /// The exact file sides in the supplied comparison.
    ///
    /// # Errors
    /// Returns a connection, access, file or host error.
    pub async fn workspace_comparison_diff(
        &self,
        session_id: String,
        listing: Arc<WorkspaceComparisonListing>,
        path: String,
    ) -> Result<FileDiff, CoreError> {
        let content = self
            .sessions()
            .comparison_file(&session_id, &listing.snapshot, &path)
            .await
            .map_err(failure)?;
        Ok(content.diff(&DiffOptions::default()).into())
    }
}
