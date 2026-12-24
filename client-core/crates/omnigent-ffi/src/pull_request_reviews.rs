//! A pull request's inline review threads: read, replied to and started through the session's
//! host. The decoding and checks are `omnigent_core::pull_request_detail::reviews`'.

use omnigent_core::pull_request_detail::reviews as core;
pub use omnigent_core::pull_request_detail::reviews::{
    ReviewAnchor, ReviewComment, ReviewCommentPage, ReviewSide, ReviewThread, ReviewThreadsPage,
};

use crate::client::ClientCore;
use crate::errors::CoreError;

/// Why `body` cannot be posted as a review comment; `None` when it can.
#[uniffi::export]
#[must_use]
pub fn review_comment_problem(body: String) -> Option<String> {
    core::review_comment_problem(&body)
}

#[uniffi::export]
impl ClientCore {
    /// A page of `pr_url`'s review threads: the first, or the one at `after_cursor` at the
    /// revision `head_sha`, `base_sha` the first page reported.
    ///
    /// # Errors
    ///
    /// As `pull_request_info`.
    pub async fn pull_request_review_threads(
        &self,
        session_id: String,
        pr_url: String,
        after_cursor: Option<String>,
        head_sha: String,
        base_sha: String,
    ) -> Result<ReviewThreadsPage, CoreError> {
        let after = after_cursor
            .as_deref()
            .map(|cursor| (cursor, head_sha.as_str(), base_sha.as_str()));
        self.sessions()
            .pull_request_review_threads(&session_id, &pr_url, after)
            .await
            .map_err(CoreError::from)
    }

    /// The page of `thread_id`'s older comments at `cursor`.
    ///
    /// # Errors
    ///
    /// As `pull_request_info`.
    pub async fn review_thread_comments(
        &self,
        session_id: String,
        pr_url: String,
        thread_id: String,
        cursor: String,
    ) -> Result<ReviewCommentPage, CoreError> {
        self.sessions()
            .review_thread_comments(&session_id, &pr_url, &thread_id, &cursor)
            .await
            .map_err(CoreError::from)
    }

    /// Replies to `thread_id`.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: `InvalidInput` for a blank or too-long reply, and the write
    /// errors.
    pub async fn reply_to_review_thread(
        &self,
        session_id: String,
        pr_url: String,
        thread_id: String,
        body: String,
    ) -> Result<ReviewComment, CoreError> {
        self.sessions()
            .reply_to_review_thread(&session_id, &pr_url, &thread_id, &body)
            .await
            .map_err(CoreError::from)
    }

    /// Starts a review thread at `anchor`.
    ///
    /// # Errors
    ///
    /// As `reply_to_review_thread`.
    pub async fn create_review_thread(
        &self,
        session_id: String,
        pr_url: String,
        body: String,
        anchor: ReviewAnchor,
    ) -> Result<ReviewThread, CoreError> {
        self.sessions()
            .create_review_thread(&session_id, &pr_url, &body, &anchor)
            .await
            .map_err(CoreError::from)
    }
}
