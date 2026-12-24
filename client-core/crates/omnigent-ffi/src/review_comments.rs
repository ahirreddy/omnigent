//! Local review comments: comments for the session's agent on lines of a pull request's diff.
//!
//! Also the text a message carries for the ones the composer attaches. The decoding and checks
//! are `omnigent_core::comments`'.

use omnigent_core::comments as core;
pub use omnigent_core::comments::{LocalReviewComment, ReviewCommentAnchor};

use crate::client::ClientCore;
use crate::errors::CoreError;

/// The text a message sends for `comments`, as the web's `formatLocalReviewComments`: an
/// instruction unless the message has its own text, then each comment's snapshot in a fence.
#[uniffi::export]
#[must_use]
pub fn format_local_review_comments(
    comments: Vec<LocalReviewComment>,
    include_instruction: bool,
) -> String {
    core::format_local_review_comments(&comments, include_instruction)
}

#[uniffi::export]
impl ClientCore {
    /// The session's review comments on pull request diffs, oldest first.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: `InvalidIdentifier`, the read errors, `InvalidPagination` and
    /// `MalformedResponse`.
    pub async fn session_review_comments(
        &self,
        session_id: String,
    ) -> Result<Vec<LocalReviewComment>, CoreError> {
        self.sessions()
            .session_review_comments(&session_id)
            .await
            .map_err(CoreError::from)
    }

    /// Leaves a comment for the session's agent at `anchor`; a server that loses the place has
    /// the comment deleted again.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: `InvalidIdentifier`, `InvalidInput` for an empty comment, the
    /// write errors, and `Rejected` when the server did not keep the place.
    pub async fn add_review_comment(
        &self,
        session_id: String,
        path: String,
        body: String,
        anchor: ReviewCommentAnchor,
    ) -> Result<LocalReviewComment, CoreError> {
        self.sessions()
            .add_review_comment(&session_id, &path, &body, &anchor)
            .await
            .map_err(CoreError::from)
    }
}
