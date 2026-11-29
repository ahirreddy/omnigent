//! The current viewer's pending pull request review and its pinned mutations.

use omnigent_core::pending_pull_request_review as core;

use crate::client::ClientCore;
use crate::errors::CoreError;
use crate::pull_request_detail::reviews::ReviewAnchor;

/// A draft on the session's code host.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct PendingReviewDraft {
    /// Opaque provider ID.
    pub id: String,
    /// The draft Markdown.
    pub body: String,
    /// Repository-relative path.
    pub path: Option<String>,
    /// Current diff line.
    pub line: Option<u32>,
    /// Can edit the draft.
    pub can_update: bool,
    /// Can delete the draft.
    pub can_delete: bool,
}

/// The provider's review belonging to the current account.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct PendingReviewSummary {
    /// Opaque provider ID.
    pub id: String,
    /// Draft review summary.
    pub body: String,
    /// Commit on which the review started.
    pub commit_oid: Option<String>,
    /// Provider draft count.
    pub comment_count: u32,
    /// Drafts included in this response.
    pub read_count: u32,
}

/// A confirmed host read, reporting whether every draft was returned.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct PendingReviewPage {
    /// The PR's current head.
    pub head_sha: String,
    /// The viewer's existing review.
    pub review: Option<PendingReviewSummary>,
    /// Both placed and unplaced drafts.
    pub drafts: Vec<PendingReviewDraft>,
    /// Whether the listing is complete.
    pub complete: bool,
}

impl From<core::Page> for PendingReviewPage {
    fn from(page: core::Page) -> Self {
        Self {
            head_sha: page.head_sha,
            review: page.review.map(|r| PendingReviewSummary {
                id: r.id,
                body: r.body,
                commit_oid: r.commit_oid,
                comment_count: r.comment_count,
                read_count: r.read_count,
            }),
            drafts: page
                .drafts
                .into_iter()
                .map(|d| PendingReviewDraft {
                    id: d.id,
                    body: d.body,
                    path: d.path,
                    line: d.line,
                    can_update: d.can_update,
                    can_delete: d.can_delete,
                })
                .collect(),
            complete: page.complete,
        }
    }
}

/// What the viewer chose to submit.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum PendingReviewEvent {
    /// Leave a review comment.
    Comment,
    /// Approve this pull request.
    Approve,
    /// Request changes before it merges.
    RequestChanges,
}

impl From<PendingReviewEvent> for core::Event {
    fn from(event: PendingReviewEvent) -> Self {
        match event {
            PendingReviewEvent::Comment => Self::Comment,
            PendingReviewEvent::Approve => Self::Approve,
            PendingReviewEvent::RequestChanges => Self::RequestChanges,
        }
    }
}

/// A specific pending-review change bound to the review and revision shown to the viewer.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum PendingReviewChange {
    /// Start a review on the displayed head.
    Start {
        /// The reviewed commit.
        commit: String,
    },
    /// Submit the confirmed review on its original commit.
    Submit {
        /// The review ID previously read.
        review: String,
        /// The reviewed commit.
        commit: String,
        /// The chosen disposition.
        event: PendingReviewEvent,
        /// Markdown supplied by the viewer.
        body: String,
    },
    /// Discard the review confirmed by the user.
    Discard {
        /// The review ID previously read.
        review: String,
    },
    /// Add a draft at the displayed lines.
    Add {
        /// The review ID previously read.
        review: String,
        /// The current head previously read.
        head: String,
        /// The pinned diff lines.
        anchor: ReviewAnchor,
        /// Markdown supplied by the viewer.
        body: String,
    },
    /// Add a draft reply to a review thread.
    Reply {
        /// The review ID previously read.
        review: String,
        /// The current head previously read.
        head: String,
        /// The existing thread ID.
        thread: String,
        /// Markdown supplied by the viewer.
        body: String,
    },
    /// Edit this draft using the digest of the body last read.
    Edit {
        /// The review ID previously read.
        review: String,
        /// The draft comment ID.
        comment: String,
        /// SHA-256 of the original Markdown.
        digest: String,
        /// Markdown supplied by the viewer.
        body: String,
    },
    /// Delete a draft belonging to the named review.
    Delete {
        /// The review ID previously read.
        review: String,
        /// The draft comment ID.
        comment: String,
    },
}

impl From<PendingReviewChange> for core::Change {
    fn from(change: PendingReviewChange) -> Self {
        match change {
            PendingReviewChange::Start { commit } => Self::Start { commit },
            PendingReviewChange::Submit {
                review,
                commit,
                event,
                body,
            } => Self::Submit {
                review,
                commit,
                event: event.into(),
                body,
            },
            PendingReviewChange::Discard { review } => Self::Discard { review },
            PendingReviewChange::Add {
                review,
                head,
                anchor,
                body,
            } => Self::Add {
                review,
                head,
                anchor: anchor.into(),
                body,
            },
            PendingReviewChange::Reply {
                review,
                head,
                thread,
                body,
            } => Self::Reply {
                review,
                head,
                thread,
                body,
            },
            PendingReviewChange::Edit {
                review,
                comment,
                digest,
                body,
            } => Self::Edit {
                review,
                comment,
                digest,
                body,
            },
            PendingReviewChange::Delete { review, comment } => Self::Delete { review, comment },
        }
    }
}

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
            .map(Into::into)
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
            .change_pending_pull_request_review(&session_id, &pr_url, &change.into())
            .await
            .map_err(CoreError::from)
    }
}
