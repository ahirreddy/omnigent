//! What a newly connected host carries over, for desktop onboarding's review. The rules are
//! `omnigent_core::import_review`.

pub use omnigent_core::import_review::{ImportReview, ImportReviewHarness};

use crate::client::ClientCore;
use crate::errors::CoreError;

#[uniffi::export]
impl ClientCore {
    /// What `host_id`'s Claude Code, Codex and Cursor carry over: credentials, MCP servers,
    /// skills and plugins.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: `InvalidIdentifier`, the reads' errors, and kind `InvalidInput`
    /// for a host the server doesn't list.
    pub async fn import_review(&self, host_id: String) -> Result<ImportReview, CoreError> {
        self.sessions()
            .import_review(&host_id)
            .await
            .map_err(CoreError::from)
    }
}
