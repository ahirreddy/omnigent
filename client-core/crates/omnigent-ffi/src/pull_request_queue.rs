//! Native merge queue membership and actions.

use crate::client::ClientCore;
use crate::errors::CoreError;
pub use omnigent_core::pull_request_queue::MergeQueue as PullRequestMergeQueue;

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
            .map_err(Into::into)
    }
}
