//! Native bindings for pull request lifecycle changes and linked stacks.

pub use omnigent_core::pull_request_lifecycle::{
    Change as PullRequestLifecycleChange, Member as PullRequestStackMember,
    Stack as PullRequestStack,
};

use crate::client::ClientCore;
use crate::errors::CoreError;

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
            .change_pull_request_lifecycle(&session_id, &pr_url, change)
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
            .map_err(CoreError::from)
    }
}
