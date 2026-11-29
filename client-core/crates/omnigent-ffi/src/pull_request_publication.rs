//! Native controls for provider-authorized operations on published PR activity.

use crate::{
    client::ClientCore, errors::CoreError, pending_review::PendingReviewEvent,
    pull_request_detail::MergeMethod,
};
use omnigent_core::pull_request_publication as core;

/// A reaction group on one comment.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct PublishedReaction {
    /// Provider reaction name.
    pub content: String,
    /// Number of reactions.
    pub count: u64,
    /// Whether the viewer reacted, when known.
    pub viewer_reacted: Option<bool>,
}

/// Published comment ID, authorized actions and observed reactions.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct CommentPublication {
    /// Numeric provider comment ID.
    pub number: u64,
    /// This account can edit its comment.
    pub can_edit: bool,
    /// This account can delete its comment.
    pub can_delete: bool,
    /// This account can change a reaction.
    pub can_react: bool,
    /// Reported reaction groups.
    pub reactions: Vec<PublishedReaction>,
}

impl From<core::CommentPublication> for CommentPublication {
    fn from(value: core::CommentPublication) -> Self {
        Self {
            number: value.number,
            can_edit: value.can_edit,
            can_delete: value.can_delete,
            can_react: value.can_react,
            reactions: value
                .reactions
                .into_iter()
                .map(|r| PublishedReaction {
                    content: r.content,
                    count: r.count,
                    viewer_reacted: r.viewer_reacted,
                })
                .collect(),
        }
    }
}

/// A specific change the user confirmed.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum PublishedPullRequestChange {
    /// Enable automatic merging at the displayed commit.
    AutoMerge {
        /// Repository merge method.
        method: MergeMethod,
        /// Confirmed head.
        head: String,
    },
    /// Resolve or reopen a thread.
    Resolution {
        /// Thread ID.
        thread: String,
        /// Desired status.
        resolved: bool,
    },
    /// Edit the viewer's existing comment.
    Edit {
        /// Is an inline comment.
        inline: bool,
        /// Numeric comment ID.
        number: u64,
        /// Original text for the provider's conditional update.
        original: String,
        /// Replacement Markdown.
        body: String,
    },
    /// Remove the viewer's comment.
    Delete {
        /// Is an inline comment.
        inline: bool,
        /// Numeric comment ID.
        number: u64,
    },
    /// Change the viewer's reaction to this comment.
    React {
        /// Is an inline comment.
        inline: bool,
        /// Numeric comment ID.
        number: u64,
        /// Reaction accepted by the provider.
        content: String,
        /// Add rather than remove.
        add: bool,
    },
    /// Submit a review without a pending review.
    Review {
        /// The selected review verdict.
        event: PendingReviewEvent,
        /// The displayed head.
        head: String,
        /// Markdown body.
        body: String,
    },
}

#[uniffi::export]
impl ClientCore {
    /// Send a scoped change and require the matching provider acknowledgement.
    ///
    /// # Errors
    ///
    /// The host no longer offers the operation or its outcome was refused or uncertain.
    pub async fn publish_pull_request_change(
        &self,
        session_id: String,
        pr_url: String,
        change: PublishedPullRequestChange,
    ) -> Result<(), CoreError> {
        use PublishedPullRequestChange as Input;
        let change = match &change {
            Input::AutoMerge { method, head } => core::Change::AutoMerge((*method).into(), head),
            Input::Resolution { thread, resolved } => core::Change::Resolution(thread, *resolved),
            Input::Edit {
                inline,
                number,
                original,
                body,
            } => core::Change::Edit {
                inline: *inline,
                number: *number,
                original,
                body,
            },
            Input::Delete { inline, number } => core::Change::Delete(*inline, *number),
            Input::React {
                inline,
                number,
                content,
                add,
            } => core::Change::React(*inline, *number, content, *add),
            Input::Review { event, head, body } => {
                core::Change::Review((*event).into(), head, body)
            }
        };
        self.sessions()
            .publish_pull_request_change(&session_id, &pr_url, change)
            .await
            .map_err(Into::into)
    }
}
