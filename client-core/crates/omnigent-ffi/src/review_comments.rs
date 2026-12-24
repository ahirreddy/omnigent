//! Local review comments: comments for the session's agent on lines of a pull request's diff.
//!
//! Also the text a message carries for the ones the composer attaches. The decoding and checks
//! are `omnigent_core::comments`'.

pub use omnigent_core::comments::{
    LocalReviewComment, ReviewCommentAnchor, format_local_review_comments,
};

use crate::client::ClientCore;
use crate::errors::CoreError;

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
