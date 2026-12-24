//! The current viewer's pending pull request review and its pinned mutations.

pub use omnigent_core::pending_pull_request_review::{
    Change as PendingReviewChange, Draft as PendingReviewDraft, Event as PendingReviewEvent,
    Page as PendingReviewPage, Review as PendingReviewSummary,
};

use crate::client::ClientCore;
use crate::errors::CoreError;

#[uniffi::export]
impl ClientCore {
    /// The viewer's pending review and its draft comments on the session host.
    ///
    /// # Errors
    ///
    /// A missing capability, host error, or malformed answer.
    pub async fn pending_pull_request_review(
        &self,
        session_id: String,
        pr_url: String,
    ) -> Result<PendingReviewPage, CoreError> {
        self.sessions()
            .pending_pull_request_review(&session_id, &pr_url)
            .await
            .map_err(CoreError::from)
    }

    /// Send this pending review edit to the session host once.
    ///
    /// # Errors
    ///
    /// A missing method, provider refusal, or an uncertain outcome to be checked.
    pub async fn change_pending_pull_request_review(
        &self,
        session_id: String,
        pr_url: String,
        change: PendingReviewChange,
    ) -> Result<Option<String>, CoreError> {
        self.sessions()
            .change_pending_pull_request_review(&session_id, &pr_url, &change)
            .await
            .map_err(CoreError::from)
    }
}
