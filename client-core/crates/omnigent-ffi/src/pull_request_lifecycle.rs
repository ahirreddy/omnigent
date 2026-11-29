//! Native bindings for pull request lifecycle changes and linked stacks.

use omnigent_core::pull_request_lifecycle as core;

use crate::client::ClientCore;
use crate::errors::CoreError;
use crate::pull_requests::PullRequestStatus;

/// A chosen lifecycle action on the current pull request.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum PullRequestLifecycleChange {
    /// Close an open pull request.
    Close,
    /// Reopen a closed pull request.
    Reopen,
    /// Convert an open pull request to a draft.
    MakeDraft,
    /// Mark a draft ready for review.
    MarkReady,
}

impl From<PullRequestLifecycleChange> for core::Change {
    fn from(change: PullRequestLifecycleChange) -> Self {
        match change {
            PullRequestLifecycleChange::Close => Self::Close,
            PullRequestLifecycleChange::Reopen => Self::Reopen,
            PullRequestLifecycleChange::MakeDraft => Self::MakeDraft,
            PullRequestLifecycleChange::MarkReady => Self::MarkReady,
        }
    }
}

/// A visible member of a provider or branch-derived stack.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct PullRequestStackMember {
    /// Canonical provider URL.
    pub url: String,
    /// The pull request number.
    pub number: u64,
    /// The current title.
    pub title: String,
    /// The current provider lifecycle state.
    pub status: PullRequestStatus,
    /// The head branch.
    pub head: Option<String>,
    /// The immutable head of this stack member.
    pub head_sha: Option<String>,
    /// Repository owning this member’s source branch.
    pub head_repository: Option<String>,
    /// The target branch.
    pub base: Option<String>,
}

/// Stack order and whether the read includes every member.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct PullRequestStack {
    /// Visible members.
    pub members: Vec<PullRequestStackMember>,
    /// The provider could not list every member.
    pub partial: bool,
    /// The provider assigned the stack's order.
    pub native: bool,
}

impl From<core::Stack> for PullRequestStack {
    fn from(stack: core::Stack) -> Self {
        Self {
            members: stack
                .members
                .into_iter()
                .map(|member| PullRequestStackMember {
                    url: member.url,
                    number: member.number,
                    title: member.title,
                    status: member.status.into(),
                    base: member.base,
                    head: member.head,
                    head_sha: member.head_sha,
                    head_repository: member.head_repository,
                })
                .collect(),
            partial: stack.partial,
            native: stack.native,
        }
    }
}

#[uniffi::export]
impl ClientCore {
    /// Close, reopen, convert to draft, or mark ready on this host.
    ///
    /// # Errors
    ///
    /// The method is unavailable, the provider refused the change or its result is uncertain.
    pub async fn change_pull_request_lifecycle(
        &self,
        session_id: String,
        pr_url: String,
        change: PullRequestLifecycleChange,
    ) -> Result<(), CoreError> {
        self.sessions()
            .change_pull_request_lifecycle(&session_id, &pr_url, change.into())
            .await
            .map_err(CoreError::from)
    }

    /// Read the provider's native stack or the host's branch-derived stack.
    ///
    /// # Errors
    ///
    /// The provider is unavailable, lacks the method or returned an unreadable stack.
    pub async fn pull_request_stack(
        &self,
        session_id: String,
        pr_url: String,
        native: bool,
    ) -> Result<Option<PullRequestStack>, CoreError> {
        self.sessions()
            .pull_request_stack(&session_id, &pr_url, native)
            .await
            .map(|value| value.map(Into::into))
            .map_err(CoreError::from)
    }
}
