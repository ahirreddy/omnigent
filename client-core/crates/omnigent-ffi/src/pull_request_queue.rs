//! Native merge queue membership and actions.

use crate::client::ClientCore;
use crate::errors::CoreError;
use omnigent_core::pull_request_queue::MergeQueue;

/// How this pull request merges through its base branch's queue.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct PullRequestMergeQueue {
    /// Whether the branch uses a merge queue.
    pub enabled: Option<bool>,
    /// Whether this PR is currently queued.
    pub queued: Option<bool>,
    /// One-based queue position, when reported.
    pub position: Option<u64>,
    /// Provider's entry state.
    pub state: Option<String>,
    /// Head revision observed on the provider.
    pub head_sha: Option<String>,
}

impl From<MergeQueue> for PullRequestMergeQueue {
    fn from(queue: MergeQueue) -> Self {
        Self {
            enabled: queue.enabled,
            queued: queue.queued,
            position: queue.position,
            state: queue.state,
            head_sha: queue.head_sha,
        }
    }
}

#[uniffi::export]
impl ClientCore {
    /// Read membership and position from the session's host.
    ///
    /// # Errors
    ///
    /// The host does not expose the queue or did not answer.
    pub async fn pull_request_merge_queue(
        &self,
        session_id: String,
        pr_url: String,
    ) -> Result<PullRequestMergeQueue, CoreError> {
        self.sessions()
            .pull_request_merge_queue(&session_id, &pr_url)
            .await
            .map(Into::into)
            .map_err(Into::into)
    }

    /// Add the confirmed head to the queue, or remove membership when no head is supplied.
    ///
    /// # Errors
    ///
    /// The host refused the change or has not confirmed its outcome.
    pub async fn change_pull_request_queue(
        &self,
        session_id: String,
        pr_url: String,
        enqueue_head: Option<String>,
    ) -> Result<PullRequestMergeQueue, CoreError> {
        self.sessions()
            .change_pull_request_queue(&session_id, &pr_url, enqueue_head.as_deref())
            .await
            .map(Into::into)
            .map_err(Into::into)
    }
}
