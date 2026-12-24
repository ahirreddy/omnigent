//! A pull request's changed files, patches, file texts and commits, read through the session's
//! host. The decoding and pinning are `omnigent_core::pull_request_detail::changes`'.

use omnigent_core::pull_request_detail::changes as core;
pub use omnigent_core::pull_request_detail::changes::{
    ChangedFile as PullRequestChangedFile, ChangedFileStatus as PullRequestFileStatus,
    CommitHeadOf, PullRequestChanges, PullRequestCommit, PullRequestCommits,
    PullRequestFileContents,
};

use super::PullRequestPatch;
use crate::client::ClientCore;
use crate::errors::CoreError;

/// The most commits the server lists for one pull request.
#[uniffi::export]
#[must_use]
#[allow(
    clippy::missing_const_for_fn,
    reason = "UniFFI exports plain functions"
)]
pub fn pull_request_commits_limit() -> u64 {
    core::PULL_REQUEST_COMMITS_LIMIT
}

/// The revision both ends name, or none.
fn revision<'a>(
    base_sha: Option<&'a str>,
    head_sha: Option<&'a str>,
) -> Option<core::Revision<'a>> {
    Some(core::Revision {
        base_sha: base_sha?,
        head_sha: head_sha?,
    })
}

#[uniffi::export]
impl ClientCore {
    /// The pull request's changed files, pinned to `base_sha`..`head_sha` when both are given.
    /// A session without a workspace answers an unavailable list.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: `InvalidIdentifier`, `Rejected` with the host's reason,
    /// `HostOffline`, the read errors and `MalformedResponse`.
    pub async fn pull_request_changes(
        &self,
        session_id: String,
        pr_url: Option<String>,
        base_sha: Option<String>,
        head_sha: Option<String>,
    ) -> Result<PullRequestChanges, CoreError> {
        self.sessions()
            .pull_request_changes(
                &session_id,
                pr_url.as_deref(),
                revision(base_sha.as_deref(), head_sha.as_deref()),
            )
            .await
            .map_err(CoreError::from)
    }

    /// The whole of `pr_url` as one unified-diff patch, pinned as `pull_request_changes` is.
    ///
    /// # Errors
    ///
    /// As `pull_request_changes`, with a `404` an error.
    pub async fn pull_request_patch(
        &self,
        session_id: String,
        pr_url: Option<String>,
        base_sha: Option<String>,
        head_sha: Option<String>,
    ) -> Result<PullRequestPatch, CoreError> {
        self.sessions()
            .pull_request_patch(
                &session_id,
                pr_url.as_deref(),
                revision(base_sha.as_deref(), head_sha.as_deref()),
            )
            .await
            .map_err(CoreError::from)
    }

    /// One file's full text before and after the pull request, for expanding context.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: `InvalidInput` for a path with empty, `.` or `..` segments;
    /// otherwise as `pull_request_patch`.
    #[allow(
        clippy::too_many_arguments,
        reason = "the route's query parameters, each optional"
    )]
    pub async fn pull_request_file_contents(
        &self,
        session_id: String,
        path: String,
        base: Option<String>,
        pr_url: Option<String>,
        previous_path: Option<String>,
        base_sha: Option<String>,
        head_sha: Option<String>,
    ) -> Result<PullRequestFileContents, CoreError> {
        self.sessions()
            .pull_request_file_contents(
                &session_id,
                &path,
                base.as_deref(),
                pr_url.as_deref(),
                previous_path.as_deref(),
                revision(base_sha.as_deref(), head_sha.as_deref()),
            )
            .await
            .map_err(CoreError::from)
    }

    /// The pull request's commits at `head_sha`, oldest first; `None` when the server or host
    /// predates the commit routes.
    ///
    /// # Errors
    ///
    /// As `pull_request_patch`, except a `404`.
    pub async fn pull_request_commits(
        &self,
        session_id: String,
        pr_url: String,
        head_sha: String,
    ) -> Result<Option<PullRequestCommits>, CoreError> {
        self.sessions()
            .pull_request_commits(&session_id, &pr_url, &head_sha)
            .await
            .map_err(CoreError::from)
    }

    /// One commit's patch; `None` when the server or host predates the commit routes.
    ///
    /// # Errors
    ///
    /// As `pull_request_commits`.
    pub async fn pull_request_commit_diff(
        &self,
        session_id: String,
        pr_url: String,
        commit_sha: String,
    ) -> Result<Option<PullRequestPatch>, CoreError> {
        self.sessions()
            .pull_request_commit_diff(&session_id, &pr_url, &commit_sha)
            .await
            .map_err(CoreError::from)
    }

    /// The pull request's changes after `from_sha` up to `head_sha`.
    ///
    /// # Errors
    ///
    /// As `pull_request_patch`; a server or host without the route is `Rejected` saying so.
    pub async fn pull_request_compare_diff(
        &self,
        session_id: String,
        pr_url: String,
        from_sha: String,
        head_sha: String,
    ) -> Result<PullRequestPatch, CoreError> {
        self.sessions()
            .pull_request_compare_diff(&session_id, &pr_url, &from_sha, &head_sha)
            .await
            .map_err(CoreError::from)
    }
}
